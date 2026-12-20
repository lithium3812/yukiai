# Yukiai (formerly Ski Meetup)

Friends separated at a ski resort see each other's live location on a resort map and meet up without calls or messages. Flutter (iOS + Android), backend is Supabase. Invite-link day groups, no accounts.

## Source of truth for decisions

Product decisions and their history live in Notion, not in this repo:

- Hub: https://app.notion.com/p/4299bbcfd20d81cf8d83fe93566e2375
- ADRs (ADR-001 to 016): https://app.notion.com/p/4299bbcfd20d-81c2-b149-f899e229b262

Read the relevant ADR before changing anything it covers. Key decisions in one line each:

- ADR-001/002: cross-platform from the start, Flutter.
- ADR-003: Supabase backend. ADR-004: Codemagic + TestFlight for iOS distribution.
- ADR-005: no personal data, ever (see constraints below). ADR-006: position-history retention (see constraints).
- ADR-009: map camera constrained to the resort area, min zoom ~13. Initial zoom is per resort (Madarao 14, Shiga Kogen 13.5 because its cluster does not fit across at 14); min zoom stays 13 for both. ADR-010: pseudo-3D (hillshade) ON by default for the bundled Madarao pack — default reversed to OFF on 2026-12-09 after real-device feedback (hillshade at 40% opacity when on, lowered to 23% by the 2026-12-10 on-device tuning); see the follow-up ADR in Notion.
- ADR-011: map readability round — pseudo-3D default OFF, weaker hillshade, quieter base map. ADR-012: base map is GSI 白地図 (blank map), maxNativeZoom 14.
- ADR-013: lifts drawn as white-cased dark lines with name labels from zoom 14; difficulty legend; piste colours follow the official Madarao map (green/red/black/purple). Its decision 1 (dots at both stations) is superseded by ADR-014. Addendum 2026-12-11 (OSM inclusion policy, `defaults` in `tool/resorts.json`, per-resort overridable): lifts = `chair_lift`/`gondola`/`cable_car`/`mixed_lift` including unnamed ones (drawn without a label); surface lifts, `zip_line`, `goods`, `yes` excluded; `aerialway` kept in the asset and parsed as `LiftLine.aerialway` but every type renders the same. `piste:type=connection` ways become 15 m ribbons merged into the untagged (grey) fill.
- ADR-014: lift direction — arrowhead at the top station at all zooms, dot at the bottom; uphill chevrons along the line from zoom 15. The generator orients every lift bottom→top from GSI DEM endpoint elevations (fallbacks: OSM station tags, then OSM way order with a warning) and emits `ele_bottom`/`ele_top`/`direction_source` (plan step D5, done 2026-12-11); `test/pistes_test.dart` requires 14/14 Madarao lifts to be `dem`.
- ADR-015: multi-resort — the creator picks the resort (create-flow picker, shown only when the registry has 2+ resorts) and the group carries it as `resort_id` (see constraints below); one registry entry per ski-connected cluster, not per ski area. Registry (`kResorts` in `lib/resorts.dart`): `madarao`, `shiga_kogen` (志賀高原 central + 焼額山 + 奥志賀, 15 areas; seeded by migration 006). DEV_PANEL builds only also get `tokyo_test` (`kTokyoTest`, 23 wards, min zoom 10.5, no pistes/lifts/hillshade — `pistesAsset` is nullable for this; seeded by migration 007) for field-testing pins/messages away from a resort; `resortRegistry(devPanel:)` builds the list.
- ADR-016: UI (end-to-end) tests use Maestro, Android first on a GitHub Actions emulator against a local Supabase stack; not a required check; iOS later on Codemagic. See `.maestro/README.md`.

## Verify your work

A change is done only when both pass:

```sh
flutter analyze
flutter test
```

Single test file: `flutter test test/<name>_test.dart`. CI (`ci.yml`) runs the same checks on pushes to `main` and on pull requests into `main`.

UI tests (Maestro, `.maestro/`) run the real debug app on an Android emulator against a local Supabase stack in `e2e-android.yml`, on pull requests that touch the app or the database. They are not a required check; read their result before merging. A pass marked flaky (only on retry) is a test to fix, not a pass.

## Hard constraints (not visible from the code)

- **No personal data.** No names, emails, accounts, or advertising IDs. The only identifier is a random UUID generated on-device (`lib/device_id.dart`); it resets on reinstall.
- **Groups end automatically the next morning (05:00 JST).** Expiry is computed server-side in `create_group`. Ended groups are deleted daily at 06:17 JST by the pg_cron job `purge-ended-groups` (`_purge_ended_groups()`, ADR-008 layer 1, migration `20261219050000`); members, positions, messages and the meeting pin go with them. Raw `position_history` deliberately has no FK to `members`, so it survives until the 30-day ADR-006 prune. Before deletion only `group_stats` (group's day, resort, member count) is kept; repeat use lives in `device_visits` (device id, group's day, resort; 400 days). "Group's day" = JST date of `expires_at` minus one day.
- **A group carries its resort; joiners never choose one.** `groups.resort_id` (FK to `public.resorts`, migration 005) is set by `create_group(p_resort_id)` and returned by `create_group`/`join_group`/`get_state`; the client stores it as `Session.resortId` (missing → `madarao`) and the map shows `resortById(session.resortId)`. The invite stays the bare 12-character code. A resort id unknown to the build shows an "update the app" dialog (leave/keep) and a degraded map without overlay or bounds. A new registry resort needs a seed row in `public.resorts` (its own migration in `supabase/migrations/`, like legacy 006 for `shiga_kogen`; `name` = the registry `shortName`) applied before a build that can create groups there ships; otherwise `create_group` returns `unknown_resort`.
- **Database changes go only through `supabase/migrations/`.** Every schema, function, grant, cron or reference-data change is a new `<UTC timestamp>_<name>.sql` file there (never edit a merged one), proven from zero by the `db-ci` workflow and applied to production by `db-deploy.yml` when a merge to `main` touches `supabase/migrations/`. Never run DDL against production through the Supabase SQL editor or MCP (`apply_migration`, `execute_sql`). The only exception is break-glass during an incident; the same day, add a migration file with the identical change and mark it applied with `supabase migration repair`. Data-losing statements need a `-- destructive-approved: <reason>` header (`tool/check_destructive_sql.py`). Never run tests or fixtures against production. Details: `supabase/README.md`.
- **Secrets stay out of this repo.** If a task seems to need a service_role key, a personal access token, or any other secret committed, stop and ask the user instead of working around it. (The publishable key in `lib/config.dart` is public by design and is the exception.)
- Supabase-specific constraints (RPC-only access, 30-day position-history deletion, statistics-only B2B sharing) live in `.claude/rules/supabase.md`, which loads automatically when you work on `supabase/**`, `lib/api.dart`, or `lib/config.dart`.

## Things that look wrong but are not

- Files import `package:material_ui/material_ui.dart` instead of `package:flutter/material.dart`. That is this project's template convention; keep it consistent.
- `assets/madarao_pistes.geojson` and the bundled hillshade tiles under `assets/terrain/` are generated data. If they need to change, edit the generator and regenerate — do not hand-edit the generated outputs. Pistes/lifts: `tool/fetch_pistes.py --resort <id>`. Hillshade: `tool/fetch_terrain_tiles.py --resort <id>`.
  - Per-resort generator settings (selection, hillshade bbox/zooms, output paths) live in `tool/resorts.json`. Selection is `select.bbox` (Madarao) or, for multi-area clusters, `select.areas` (OSM `landuse=winter_sports` ids; the bbox is then only the fetch window, and scope is just that list). `--propose <seed area>` prints the ski-connected cluster, gaps and proposed bounds without writing anything; its top-level `defaults` hold the lift-type/piste-type/connection policy (ADR-013 addendum). `test/resort_config_test.dart` fails if `lib/resorts.dart` drifts from it. The UTM zone is derived from the bbox centre longitude.
  - Generation runs on any OS (including the dev VM) in a venv: `python3 -m venv ~/.venvs/yukiai-tool && ~/.venvs/yukiai-tool/bin/pip install -r tool/requirements.txt`.
  - Overpass: the script tries `overpass-api.de` first, then the `maps.mail.ru` mirror. `--overpass-url` (repeatable) replaces that list. overpass-api.de has banned the dev VM's IP before, so expect to need the mirror.
  - Every generation also writes a QA report to `build/qa/<id>.md`/`.json` (checks L1–L8, P1–P5, O1–O5 from the Shiga plan; exit code 1 on FAIL, the asset is still written). Python tests: `~/.venvs/yukiai-tool/bin/python -m unittest discover -s tool/tests`.
  - `--save-raw DIR` keeps the verbatim Overpass response as `DIR/<id>.overpass.json` (and its query as `<id>.overpass.ql`) plus the sampled lift-endpoint DEM elevations as `DIR/<id>.dem.json`. `--from-raw DIR` regenerates from both offline, and the output is byte-identical for the same input. `--from-raw DIR --refresh-dem` re-samples the DEM live and rewrites `<id>.dem.json`. Committed raw inputs live in `tool/raw/` (Madarao: `--from-raw tool/raw`); DEM tiles themselves are never committed.
- Piste areas are only partly real OSM polygons. Most groomed runs exist in OSM only as centerlines, so the generator buffers them into ribbons of a fixed width per difficulty and merges each difficulty into one shape. Ribbon widths are estimates, not surveyed run widths.
- The pseudo-3D hillshade layer is OFF by default and the toggle turns it on, at reduced strength (`kHillshadeOpacity` = 0.23 in `lib/terrain_tiles.dart`; 0.40 until the 2026-12-10 on-device tuning). This reverses ADR-010's default-on after a real-device test on 2026-12-09, where the relief competed with piste/lift/pin information. That is a product decision, not a bug.
- The map camera's centre is held inside the resort area, and the minimum zoom is 13 (ADR-009: each `Resort`'s `cameraBounds` and `minZoom` in the resort registry `lib/resorts.dart`, e.g. `kMadarao`, `kShigaKogen`; `GroupMapPage` takes its map options from a `Resort`). Users cannot scroll away from the resort by design.
- Lift labels are hidden below zoom 14 (`kLiftLabelMinZoom` in `lib/lift_labels.dart`), and at any zoom some labels are dropped when they would overlap a longer lift's label (ADR-013). This is intended, not missing data. Unnamed lifts are also drawn deliberately without a label (ADR-013 addendum); Madarao and Shiga Kogen currently happen to have every lift named.
- Course-name labels are hidden below zoom 15 (`kCourseLabelMinZoom` in `lib/course_labels.dart`, one step stricter than lifts), and at any zoom a course label is dropped when it would overlap a lift label (lifts always win) or a longer course's label. Unnamed and connection pistes, and courses whose longest OSM way is under 150 m (`MIN_COURSE_LABEL_M` in `tool/fetch_pistes.py`), get no label. The generator emits one `course_label` Point per name (spelling variants such as `SAWA2`/`SAWA 2` merged); the merged piste areas themselves still carry no names. Added 2026-12-13; not yet tuned on device.
- Each lift's top station is an arrowhead and its bottom station is a dot; the two ends deliberately use different symbols (ADR-014, `lib/lift_direction.dart`). The app treats a lift's first vertex as the bottom; the generator guarantees that order (DEM-checked, reversing ways digitised top→bottom).
- Uphill chevrons along lifts are intentionally absent below zoom 15 (`kLiftChevronMinZoom`). Short lifts may show none even at zoom 15 or above, because chevrons are spaced 72 px apart on screen with end insets and a gap at the label midpoint. Because the spacing is in screen pixels, the chevrons' ground positions slide while zooming. That is by design.

## Distribution

- Android debug APK: GitHub Actions workflow `build-android.yml`.
- iOS: Codemagic workflow `ios-testflight` in `codemagic.yaml`. Its App Store Connect integration must be named exactly `Yukiai`.
- `DEV_PANEL` / Codemagic workflow `ios-testflight-tuning` is a dev-only build for picking map style values on device; chosen values get baked into the constants afterwards.
  - Last tuned on device 2026-12-10; baked-in values: piste fill alpha easy 0.40, intermediate 0.40, advanced 0.18, expert/freeride 0.20 (`kLegendDifficulties` in `lib/pistes.dart`); hatch spacing 30 m, hatch alpha 0.80 (`lib/hatch.dart`); hillshade opacity 0.23 (`lib/terrain_tiles.dart`); lift label font size 11 (`lib/lift_labels.dart`).
  - Easy/intermediate alpha (0.40) and hatch alpha (0.80) sit at the panel's current slider maximums (`kPisteAlphaRange` / `kHatchAlphaRange` in `lib/map_style_tuning.dart`). Widen those ranges before the next tuning round if the user may want to go higher.
  - `test/pistes_test.dart` caps piste fill alpha at <= 0.40, above ADR-011's original < 0.3, to allow these tuned values.
- Database: Supabase CLI layout in `supabase/` (`config.toml`, `migrations/`, `seed.sql` for local/CI only, `tests/smoke.sql`). `migrations/20261212000000_baseline.sql` recreates the production schema from zero and is repair-marked as applied in production rather than executed. The old `schema.sql` and numbered `migration-00*.sql` files are frozen history in `supabase/legacy/`. CI: `db-ci.yml` (from-zero build, smoke tests, destructive gate; no secrets).
