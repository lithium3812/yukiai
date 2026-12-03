-- Ski Meetup migration 003: ADR-006 30-day retention for position_history.
-- Idempotent: safe to run more than once.
--
-- position_history accumulates one archived row per position update
-- (throttled to 1 row / 30 s per member by update_position). ADR-006
-- (decided 2026-12-03) says raw position history is kept for at most
-- 30 days: rows whose recorded_at is older than 30 days are deleted
-- automatically, once a day, by pg_cron inside the database.
-- positions (the current-position table) is NOT touched: it holds one
-- row per member and disappears with the member/group by cascade.

-- ---------- extension ----------

-- pg_cron is available on Supabase (verified: pg_available_extensions
-- lists pg_cron 1.6.4); it installs into its own "cron" schema.
create extension if not exists pg_cron;

-- ---------- index supporting the age-based delete ----------

create index if not exists position_history_recorded_at
  on public.position_history (recorded_at);

-- ---------- pruning function (internal, NOT exposed as API) ----------

create or replace function public._prune_position_history()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deleted integer;
begin
  delete from public.position_history
  where recorded_at < now() - interval '30 days';
  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$$;

revoke execute on function public._prune_position_history() from public;

-- ---------- daily schedule ----------

-- 03:17 UTC = 12:17 JST, after the morning group expiry (05:00 JST) and
-- clear of the keep-alive window. cron.schedule with a job name is an
-- upsert, so re-running this migration keeps exactly one job.
select cron.schedule(
  'prune-position-history',
  '17 3 * * *',
  $$select public._prune_position_history()$$
);
