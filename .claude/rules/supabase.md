---
paths: ["supabase/**", "lib/api.dart", "lib/config.dart"]
---

# Supabase constraints (ADR-003, ADR-005, ADR-006)

- **Access is RPC-only.** RLS denies all direct table access for anon/authenticated roles. If you need data the app cannot reach today, add or extend a security-definer RPC in a new migration file in `supabase/migrations/` (and extend `supabase/tests/smoke.sql`) — do not add direct table queries from the app. `supabase/legacy/` is frozen history; never edit it. DB changes ship by merge via the pipeline; never apply DDL by hand (SQL editor/MCP) except break-glass, followed same-day by a migration file + repair marking.
- **Raw position history is deleted after 30 days** (pg_cron job in the database, legacy migration 003, now in the baseline migration). Do not add features that retain it longer; if a design seems to need longer retention, stop and raise it against ADR-006 first.
- **B2B data sharing is population-wide statistics only.** Do not build exports of raw trajectories or per-group records.
- **Keys:** the publishable key in `lib/config.dart` is public by design. The service_role key and Supabase personal access tokens never enter this repo or the app; if a task seems to require one, stop and ask the user instead of working around it.
