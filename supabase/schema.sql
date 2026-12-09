-- TextGen database schema. Run this whole file in Supabase > SQL Editor.

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null,
  avatar_url text,
  -- privacy switch: if true, others may see "Typing with <your contact's name>"
  show_typing_name boolean not null default false,
  last_seen timestamptz default now(),
  created_at timestamptz default now()
);

create table public.conversations (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz default now()
);

create table public.conversation_members (
  conversation_id uuid references public.conversations(id) on delete cascade,
  user_id uuid references public.profiles(id) on delete cascade,
  primary key (conversation_id, user_id)
);

create table public.messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 4000),
  created_at timestamptz default now(),
  seen_at timestamptz
);
create index on public.messages (conversation_id, created_at desc);

-- Create profile automatically on sign-up
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, coalesce(new.raw_user_meta_data->>'display_name', split_part(new.email, '@', 1)));
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Membership helper (security definer avoids RLS recursion)
create or replace function public.is_member(conv uuid) returns boolean
language sql security definer set search_path = public stable as $$
  select exists (select 1 from conversation_members
                 where conversation_id = conv and user_id = auth.uid());
$$;

-- Open (or create) a 1-to-1 chat with another user
create or replace function public.get_or_create_dm(other uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare conv uuid;
begin
  select a.conversation_id into conv
  from conversation_members a join conversation_members b
    on a.conversation_id = b.conversation_id
  where a.user_id = auth.uid() and b.user_id = other
    and (select count(*) from conversation_members m where m.conversation_id = a.conversation_id) = 2
  limit 1;
  if conv is null then
    insert into conversations default values returning id into conv;
    insert into conversation_members values (conv, auth.uid()), (conv, other);
  end if;
  return conv;
end $$;

-- Row Level Security
alter table public.profiles enable row level security;
alter table public.conversations enable row level security;
alter table public.conversation_members enable row level security;
alter table public.messages enable row level security;

create policy "profiles readable by signed-in users" on public.profiles
  for select to authenticated using (true);
create policy "edit own profile" on public.profiles
  for update to authenticated using (id = auth.uid());

create policy "members see conversation" on public.conversations
  for select to authenticated using (public.is_member(id));
create policy "members see members" on public.conversation_members
  for select to authenticated using (public.is_member(conversation_id));

create policy "members read messages" on public.messages
  for select to authenticated using (public.is_member(conversation_id));
create policy "members send messages" on public.messages
  for insert to authenticated
  with check (sender_id = auth.uid() and public.is_member(conversation_id));
create policy "recipient marks seen" on public.messages
  for update to authenticated
  using (public.is_member(conversation_id) and sender_id <> auth.uid());

-- Realtime for live messages
alter publication supabase_realtime add table public.messages;
