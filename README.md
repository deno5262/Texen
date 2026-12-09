# TextGen

A Messenger-style chat app built with Flutter, Supabase (auth, database, realtime, storage) and Firebase (push notifications only).

## Step 1 features (this version)
- Email sign up / log in
- Search people and start 1-to-1 chats
- Realtime messages, Sent / Seen receipts
- Online (active) indicator
- "Typing..." in the open chat
- **TextGen exclusive:** other contacts see "Typing with another..." when you are chatting with someone.
  If you turn on *Settings > Show who I'm typing with*, they see "Typing with <name>..." instead.

## Setup
1. The database is already set up in the TextGen Supabase project (schema.sql is kept for reference or a fresh project).
2. In **Authentication > Providers > Email**, turn off "Confirm email" while testing.
3. `lib/config.dart` is already filled with the TextGen project URL and anon key.
4. Install Flutter, then in this folder run:
   ```
   flutter create . --project-name texgen --org com.texgen
   flutter pub get
   flutter run
   ```
   (`flutter create .` generates the android/ and ios/ folders without touching `lib/`.)

## Next steps (not built yet)
- (done in v0.2) Firebase push notifications: needs the FCM_SERVICE_ACCOUNT secret in Supabase Edge Functions
- Photos, voice messages, file sharing (Supabase Storage)
- Group chats, reactions, replies, delete/unsend
- Voice/video calls (WebRTC), stories
- AI features
