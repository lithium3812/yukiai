# Yukiai database (Supabase)

The schema lives in `supabase/migrations/` as Supabase CLI migrations.
That directory is the only source of truth for the database; production
is changed only by applying these files (pipeline, see below).

```
supabase/
  config.toml          Supabase CLI config (local stack + CI; no secrets)
  migrations/          <UTC timestamp>_<snake_name>.sql, applied in order
  seed.sql             local/CI only; production never runs it (empty today)
  tests/smoke.sql      SQL smoke tests run by CI after a from-zero build
  legacy/              pre-pipeline schema.sql + migration-002..007 (history only)
```

`legacy/` is frozen. Do not edit it and do not apply it anywhere; it is kept
only to show how production got to the baseline.

## Making a schema change

1. Add a new file `supabase/migrations/<YYYYMMDDHHMMSS>_<snake_name>.sql`,
   using the current UTC time, e.g. `20270105093000_add_group_color.sql`
   (or `supabase migration new add_group_color`). Never edit a migration
   that has already been merged; fix forward with a new file.
2. Follow the existing rules: RPC-only access (security-definer functions
   + explicit `grant execute ... to anon`; helpers that are not API get
   `revoke execute ... from public, anon, authenticated`, because
   Supabase's default privileges grant EXECUTE to anon/authenticated
   directly), RLS on every table, one
   signature per RPC (drop the old signature and create the new one in
   the same migration, or add a `_v2`), and expand -> migrate -> contract
   across PRs because old app builds stay in the field.
3. Open a PR. `db-ci` builds an empty local database from the baseline,
   replays the baseline once more (idempotency, checked before any later
   migration is applied), applies the remaining migrations with
   `supabase migration up`, runs `tests/smoke.sql`, and runs the
   destructive gate. It also fails if `seed.sql` contains any SQL
   statement. Extend `tests/smoke.sql` when you add or change RPCs; it
   asserts that anon can execute exactly the RPC allowlist, so a new RPC
   must be added to `v_rpcs` there.
4. After merge, the deploy workflow applies it to production
   (`supabase db push`; Phase 2, not live yet). The database must be
   deployed before any app build that depends on the change.

## Destructive gate

`tool/check_destructive_sql.py` (run in `db-ci`) fails if a migration
contains

- `drop table`, `drop schema`, `alter table ... drop [column]`,
- `truncate` (not the `truncate` privilege or trigger event),
- `delete from` without its own `where` (a `where` elsewhere in the
  statement, e.g. after a data-modifying CTE, does not count),
- `alter [column] ... type` / `set data type`,

unless the file's header (the comment lines before the first statement)
contains

```sql
-- destructive-approved: <reason>
```

Replacing code objects (`drop function/policy/trigger/index/view` then
create) is not flagged. Dynamic SQL (`execute '...'` in a DO block or
function) is not inspected; review it by hand. Approved files are printed as `APPROVED <file>`;
the deploy workflow (Phase 2) does not auto-apply them and needs a manual
run with a typed confirmation instead. Self-tests:
`python3 -m unittest discover -s tool/tests -p 'test_check_destructive_sql.py'`.

## Baseline and repair marking

`migrations/20261212000000_baseline.sql` recreates the whole production
database (extensions, tables, RLS lock-down, RPCs, grants, the ADR-006
pg_cron job, resorts rows) on an empty database. Production already has all
of it, so it is **not executed there**. Instead its version is recorded as
applied, once:

```sh
supabase migration repair --status applied 20261212000000 --db-url "$SUPABASE_DB_URL"
```

`migration repair` writes only to `supabase_migrations.schema_migrations`
(no DDL, no data change). Any stray history rows written earlier by MCP
`apply_migration` are marked `--status reverted <version>` in the same
one-off run. This must happen **before** a deploy workflow exists;
otherwise `db push` would try to run the baseline against production.
The deploy workflow refuses to run unless the baseline version is in the
remote history.

## Rebuild from scratch

For a new or replacement Supabase project:

1. Create the project (region Tokyo). Check `SHOW server_version;` and keep
   `[db] major_version` in `config.toml` equal to it.
2. Dashboard -> Connect -> Session pooler (port 5432; not the transaction
   pooler 6543): copy the URI, and store it as the GitHub Actions secret
   `SUPABASE_DB_URL`; set the variable `SUPABASE_PROJECT_REF`.
3. Apply every migration from zero:
   `supabase db push --db-url "$SUPABASE_DB_URL"` (from the deploy
   workflow's `workflow_dispatch`, or locally with the CLI). Do **not**
   repair-mark the baseline on a fresh project; it must actually run.
4. Point the app at the new project (`lib/config.dart`: URL + publishable
   key) and ship a build.

Locally (needs Docker): `supabase start` builds the stack from
`migrations/` + `seed.sql`; `supabase db reset` rebuilds it; then
`psql postgresql://postgres:postgres@127.0.0.1:54322/postgres -v ON_ERROR_STOP=1 -f supabase/tests/smoke.sql`.
The CLI version used by CI is pinned in `.github/workflows/db-ci.yml`.

## Never

- DDL through the Supabase SQL editor or MCP (`apply_migration`,
  `execute_sql`) against production, except break-glass (see CLAUDE.md).
- Smoke or fixture tests against production.
- Secrets (DB URL, service_role key, access tokens) in this repo.
