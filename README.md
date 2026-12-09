# TextGen

Messenger-style chat app: Flutter + Supabase (auth, database, realtime, storage) + Firebase (push only).

## Features (v0.3)
- Email login, Bangla/English switch, dark HUD design
- Typing sound + vibration on every character typed
- 1-to-1 and group chats, unread badges, "Active now" row
- Text, photos, voice messages, reactions, replies, edit, unsend, seen receipts
- "Typing with another..." / "Typing with <name>..." (privacy switch in Settings)
- Push notifications (needs FCM_SERVICE_ACCOUNT secret in Supabase)
- Profile photo and name editing

## Build
Upload the zip to the GitHub repo root. The workflow in .github/workflows/deploy.yml unpacks it,
builds the APK and publishes it under Releases.
Database: supabase/schema.sql is the original v1 schema; later changes were applied directly (see supabase/migration_v3.sql).
