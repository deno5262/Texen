# TextGen

Messenger-style chat app: Flutter + Supabase (auth, database, realtime, storage) + Firebase (push only).

## Features (v0.5)
- Typing click + vibration preloaded (in sync), separate typing/app sound and vibration switches
- Sent / Delivered / Seen states, lock-screen notification privacy (full / name only / hidden)
- Profile: photo, banner, bio, 24h note, nicknames, group rename + photo

## Features (v0.4)
- Messenger-style home: stories row, search, tabs (Chats / People / Menu), long-press chat options (pin, archive, mute, group, unread, restrict, block, delete)
- Content-sized bubbles, tap a message for date/seen, seen avatars, long-press overlay with reactions, Reply/Copy/Delete/More (reminder, pin, forward)
- Notifications with TextGen icon + sender photo; muted/blocked chats stay silent

## Earlier (v0.3)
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
