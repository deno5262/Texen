import { createClient } from "npm:@supabase/supabase-js@2";

// Sends a push notification (Firebase FCM v1) for a message the caller just sent.
// Secret needed: FCM_SERVICE_ACCOUNT = the full Firebase service-account JSON.

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function b64url(input: ArrayBuffer | string): string {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : new Uint8Array(input);
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function fcmAccessToken(sa: { client_email: string; private_key: string }): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = b64url(JSON.stringify({
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  }));
  const pem = sa.private_key.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"],
  );
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${claims}`));
  const jwt = `${header}.${claims}.${b64url(sig)}`;
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: jwt }),
  });
  const json = await res.json();
  if (!json.access_token) throw new Error("FCM auth failed");
  return json.access_token;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const jwt = (req.headers.get("Authorization") ?? "").replace("Bearer ", "");
    const { data: u } = await admin.auth.getUser(jwt);
    if (!u?.user) return new Response("unauthorized", { status: 401, headers: cors });

    const { message_id, reaction } = await req.json();
    const { data: msg } = await admin.from("messages").select("*").eq("id", message_id).single();
    if (!msg) return new Response("not found", { status: 404, headers: cors });
    const isReaction = typeof reaction === "string" && reaction.length > 0;
    const actorId = u.user.id; // the person who sent the message, or who reacted to it
    if (isReaction) {
      // only a real reaction by the caller on a message of someone else
      if (msg.sender_id === actorId) return new Response("self", { headers: cors });
      const { data: rx } = await admin.from("message_reactions").select("emoji")
        .eq("message_id", message_id).eq("user_id", actorId).maybeSingle();
      if (!rx) return new Response("forbidden", { status: 403, headers: cors });
    } else if (msg.sender_id !== actorId) {
      return new Response("forbidden", { status: 403, headers: cors });
    }

    let recipientIds: string[];
    if (isReaction) {
      recipientIds = [msg.sender_id];
    } else {
      const { data: members } = await admin.from("conversation_members")
        .select("user_id").eq("conversation_id", msg.conversation_id).neq("user_id", actorId);
      recipientIds = (members ?? []).map((m) => m.user_id);
    }
    if (!recipientIds.length) return new Response("no recipients", { headers: cors });

    // skip people who muted this chat, blocked or restricted the sender
    const { data: prefs } = await admin.from("conversation_prefs")
      .select("user_id,muted_until").eq("conversation_id", msg.conversation_id).in("user_id", recipientIds);
    const muted = new Set((prefs ?? []).filter((p) => p.muted_until && new Date(p.muted_until) > new Date()).map((p) => p.user_id));
    const { data: blocks } = await admin.from("user_blocks")
      .select("user_id,blocked,restricted").eq("target_id", actorId).in("user_id", recipientIds);
    const silenced = new Set((blocks ?? []).filter((b) => b.blocked || b.restricted).map((b) => b.user_id));
    recipientIds = recipientIds.filter((id) => !muted.has(id) && !silenced.has(id));
    if (!recipientIds.length) return new Response("all muted", { headers: cors });

    const { data: tokens } = await admin.from("device_tokens").select("token,user_id,v").in("user_id", recipientIds);
    if (!tokens?.length) return new Response("no tokens", { headers: cors });

    const { data: sender } = await admin.from("profiles").select("display_name,avatar_url").eq("id", actorId).single();
    const { data: conv } = await admin.from("conversations").select("is_group,title").eq("id", msg.conversation_id).single();
    const realName = sender?.display_name ?? "TextGen";

    // each recipient sees the nickname THEY gave this person
    const { data: nicks } = await admin.from("nicknames").select("user_id,nickname")
      .eq("target_id", actorId).in("user_id", recipientIds);
    const nickBy = new Map((nicks ?? []).map((n) => [n.user_id as string, n.nickname as string]));

    const callMatch = typeof msg.body === "string" && msg.body.startsWith("\u200b\u200bCALL|");
    let snippet = msg.deleted_at ? "" : msg.kind === "image" ? "\ud83d\udcf7 Photo" : msg.kind === "voice" ? "\ud83c\udfa4 Voice message" : callMatch ? "\ud83d\udcde Call" : String(msg.body ?? "");

    const { data: pv } = await admin.from("profiles").select("id,notif_preview").in("id", recipientIds);
    const mode = new Map((pv ?? []).map((p) => [p.id, p.notif_preview as string]));

    const saRaw = Deno.env.get("FCM_SERVICE_ACCOUNT");
    if (!saRaw) return new Response("FCM_SERVICE_ACCOUNT secret missing", { status: 500, headers: cors });
    const sa = JSON.parse(saRaw);
    const access = await fcmAccessToken(sa);

    for (const { token, user_id, v } of tokens) {
      const m = mode.get(user_id) ?? "full";
      const name = nickBy.get(user_id) ?? realName;
      let text = isReaction ? `reacted ${reaction} to: ${snippet}` : snippet;
      if (m === "name") text = isReaction ? "reacted to your message" : "\u2022\u2022\u2022";
      let t = conv?.is_group ? (conv.title ?? "Group") : name;
      let b = conv?.is_group ? `${name}: ${text}` : (isReaction ? `${name} ${text}` : text);
      let sname = name;
      let avatar = sender?.avatar_url ?? "";
      if (m === "hidden") { t = "TextGen"; b = "New message"; text = "New message"; sname = "TextGen"; avatar = ""; }
      b = b.slice(0, 200); text = text.slice(0, 200);
      const message: Record<string, unknown> = {
        token,
        data: { conversation_id: msg.conversation_id, title: t, body: b, avatar, sender: sname, sender_id: actorId, text, is_group: conv?.is_group ? "1" : "0" },
        android: { priority: "HIGH" },
      };
      // old app versions (v1) cannot build a notification from data, so let the system show it
      if ((v ?? 1) < 2) message.notification = { title: t, body: b };
      const r = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
        method: "POST",
        headers: { Authorization: `Bearer ${access}`, "Content-Type": "application/json" },
        body: JSON.stringify({ message }),
      });
      if (r.status === 404) await admin.from("device_tokens").delete().eq("token", token); // dead token
    }
    return new Response("sent", { headers: cors });
  } catch (e) {
    return new Response(String(e), { status: 500, headers: cors });
  }
});
