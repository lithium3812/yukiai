# Ski Meetup

Friends separated at a ski resort see each other's live location on a resort map and meet up without calls or messages. Flutter (iOS + Android), backend is Supabase. Invite-link day groups, no accounts.

## Source of truth for decisions

Product decisions and their history live in Notion, not in this repo:

- Hub: https://app.notion.com/p/4299bbcfd20d81cf8d83fe93566e2375
- ADRs (ADR-001 to 006): https://app.notion.com/p/4299bbcfd20d-81c2-b149-f899e229b262

Read the relevant ADR before changing anything it covers. Key decisions in one line each:

- ADR-001/002: cross-platform from the start, Flutter.
- ADR-003: Supabase backend. ADR-004: Codemagic + TestFlight for iOS distribution.
- ADR-005: no personal data, ever (see constraints below). ADR-006: position-history retention (see constraints).

## Verify your work

A change is done only when both pass:

```sh
flutter analyze
flutter test
```

Single test file: `flutter test test/<name>_test.dart`. CI (GitHub Actions) runs the same checks on every push.

## Hard constraints (not visible from the code)

- **No personal data.** No names, emails, accounts, or advertising IDs. The only identifier is a random UUID generated on-device (`lib/device_id.dart`); it resets on reinstall.
- **Supabase access is RPC-only.** RLS denies all direct table access for anon/authenticated roles. All reads/writes go through the security-definer RPCs in the schema. Never add direct table queries from the app.
- **Raw position history is deleted after 30 days** (pg_cron job in the database, migration 003). B2B data sharing is population-wide statistics only — never raw trajectories or per-group records.
- **Groups end automatically the next morning (05:00 JST).** Expiry is computed server-side in `create_group`.
- **Keys:** the publishable key in `lib/config.dart` is public by design. Never commit a service_role key, a Supabase personal access token, or any other secret to this repo.

## Things that look wrong but are not

- Files import `package:material_ui/material_ui.dart` instead of `package:flutter/material.dart`. That is this project's template convention; keep it consistent.
- `assets/madarao_pistes.geojson` and the bundled hillshade tiles under `assets/terrain/` are generated data. Regenerate tiles with `tool/fetch_terrain_tiles.py`; do not hand-edit them.
- The pseudo-3D hillshade layer is opt-in and OFF by default (2D is the default view). That is a product decision, not a bug.

## Distribution

- Android debug APK: GitHub Actions workflow `build-android.yml`.
- iOS: Codemagic workflow `ios-testflight` in `codemagic.yaml`. Its App Store Connect integration must be named exactly `SkiMeetup`.
- Database schema and migrations live in `supabase/` in this repo (`schema.sql` is canonical; migrations are numbered and applied in order).
