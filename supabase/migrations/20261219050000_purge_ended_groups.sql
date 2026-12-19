-- ADR-008 layer 1: delete ended groups' session data (2026-12-19).
--
-- Plan (approved 2026-12-19):
--   https://app.notion.com/p/43b9bbcfd20d81faafe8e4219302a72d
--
-- What changes
--   1. position_history no longer references members. Deleting a member
--      (group purge, end_group, leave_group, remove_member) keeps its raw
--      history, which ADR-006 still deletes after 30 days. Once the member
--      row is gone, member_id is only an opaque random id: it no longer
--      leads to a display name or a device id.
--   2. device_visits (device_id, visit_date, resort_id): repeat-use
--      measurement (ADR-005, ADR-008 layer 3) that survives group
--      deletion. Written when someone creates or joins a group, backfilled
--      here from existing members, deleted after 400 days. No name, no
--      group id, no position.
--   3. group_stats (stat_date, resort_id, member_count): one row per group,
--      written just before the group is deleted (by the daily purge or by
--      end_group). No group id, token or time of day. Internal source for
--      population-wide statistics only (ADR-006, ADR-015 rationale 4).
--   4. _purge_ended_groups(): deletes every group whose expires_at has
--      passed (members, positions, messages and meeting pin go with it by
--      the existing ON DELETE CASCADE), and prunes device_visits older
--      than 400 days. pg_cron runs it daily at 21:17 UTC (06:17 JST, about
--      an hour after groups end at 05:00 JST).
--
-- Dates
--   visit_date and stat_date are the group's day, never the day the purge
--   ran: the JST date of expires_at minus one day. create_group sets
--   expires_at to 05:00 JST on the day after the JST calendar day of
--   creation, so this is always the JST date the group was created (a
--   group created 00:00-04:59 JST counts for that calendar day). A member
--   who joins before 05:00 the next morning counts for the group's day.
--
-- Double counting
--   A group's stats row is written by _end_group_and_record() only, which
--   locks the group row, writes the row and deletes the group in one
--   transaction. The purge skips groups locked by a concurrent end_group,
--   and a group that is already deleted cannot be found again.
--
-- Not in this file
--   The purge is NOT run here. Its first run is the first 06:17 JST after
--   this migration is applied.
--
-- Privileges
--   New tables: RLS on, every privilege revoked from anon, authenticated
--   and service_role. New helpers: EXECUTE revoked from public, anon,
--   authenticated and service_role. This matches production (where
--   default privileges for these roles are already revoked, Issue #13) and
--   a database rebuilt from these files alike.

-- ---------- 1. keep raw history when members are deleted ----------

alter table public.position_history
  drop constraint if exists position_history_member_id_fkey;

-- ---------- 2. tables ----------

create table if not exists public.device_visits (
  device_id text not null,
  visit_date date not null,
  resort_id text not null references public.resorts(id),
  primary key (device_id, visit_date, resort_id)
);
-- Supports the 400-day retention delete.
create index if not exists device_visits_visit_date
  on public.device_visits (visit_date);

create table if not exists public.group_stats (
  id uuid primary key default gen_random_uuid(),
  stat_date date not null,
  resort_id text not null references public.resorts(id),
  member_count int not null check (member_count >= 0)
);
create index if not exists group_stats_stat_date
  on public.group_stats (stat_date);

alter table public.device_visits enable row level security;
alter table public.group_stats enable row level security;
revoke all on public.device_visits, public.group_stats
  from anon, authenticated, service_role;

-- ---------- 3. internal helpers (NOT exposed as API) ----------

-- A group's day: the JST date of its expiry minus one day (see header).
create or replace function public._group_day(p_expires_at timestamptz)
returns date
language sql
stable
set search_path = public
as $$
  select ((p_expires_at at time zone 'Asia/Tokyo') - interval '1 day')::date;
$$;

-- Record one device_visits row per device of this group's members for
-- the group's day and resort. Same device + day + resort collapses to one
-- row. Used by create_group, join_group and the backfill below.
create or replace function public._record_group_device_visits(p_group_id uuid)
returns void
language sql
security definer
set search_path = public
as $$
  insert into public.device_visits (device_id, visit_date, resort_id)
  select distinct m.device_id, public._group_day(g.expires_at), g.resort_id
  from public.members m
  join public.groups g on g.id = m.group_id
  where g.id = p_group_id
    and m.device_id is not null and m.device_id <> ''
  on conflict do nothing;
$$;

-- Write the group's stats row, then delete the group (cascades to
-- members, positions, messages, meeting pin). Returns false if the group
-- no longer exists, e.g. a concurrent purge or end_group deleted it.
create or replace function public._end_group_and_record(p_group_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group public.groups;
  v_count int;
begin
  select * into v_group from public.groups
  where id = p_group_id
  for update;
  if v_group.id is null then
    return false;
  end if;
  select count(*) into v_count from public.members where group_id = v_group.id;
  insert into public.group_stats (stat_date, resort_id, member_count)
  values (public._group_day(v_group.expires_at), v_group.resort_id, v_count);
  delete from public.groups where id = v_group.id;
  return true;
end;
$$;

-- ADR-008 layer 1: delete every ended group, and device_visits older
-- than 400 days. Run daily by the pg_cron job below; returns the number
-- of groups deleted.
create or replace function public._purge_ended_groups()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
  v_deleted integer := 0;
begin
  for v_id in
    select g.id from public.groups g
    where g.expires_at <= now()
    order by g.expires_at
    for update skip locked
  loop
    if public._end_group_and_record(v_id) then
      v_deleted := v_deleted + 1;
    end if;
  end loop;
  delete from public.device_visits
  where visit_date < (now() at time zone 'Asia/Tokyo')::date - 400;
  return v_deleted;
end;
$$;

revoke execute on function public._group_day(timestamptz)
  from public, anon, authenticated, service_role;
revoke execute on function public._record_group_device_visits(uuid)
  from public, anon, authenticated, service_role;
revoke execute on function public._end_group_and_record(uuid)
  from public, anon, authenticated, service_role;
revoke execute on function public._purge_ended_groups()
  from public, anon, authenticated, service_role;

-- ---------- 4. backfill device_visits from existing members ----------

-- Source: members.device_id (null and '' skipped), groups.resort_id, and
-- the group's day from groups.expires_at. Duplicates collapse.
select public._record_group_device_visits(g.id) from public.groups g;

-- ---------- 5. RPCs: same signatures, now record device_visits / stats ----------

-- Unchanged from the baseline except the _record_group_device_visits call.
create or replace function public.create_group(
  p_name text, p_device_id text default null,
  p_resort_id text default 'madarao'
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group public.groups;
  v_member public.members;
  v_expires timestamptz;
begin
  if p_name is null or length(trim(p_name)) < 1 or length(p_name) > 20 then
    return jsonb_build_object('error', 'invalid_name');
  end if;
  if p_resort_id is null
     or not exists (select 1 from public.resorts r where r.id = p_resort_id) then
    return jsonb_build_object('error', 'unknown_resort');
  end if;
  v_expires := (date_trunc('day', now() at time zone 'Asia/Tokyo')
                + interval '29 hours') at time zone 'Asia/Tokyo';
  insert into public.groups (token, expires_at, resort_id)
  values (public._gen_token(12), v_expires, p_resort_id)
  returning * into v_group;
  insert into public.members (group_id, name, member_token, is_host, device_id)
  values (v_group.id, trim(p_name), encode(extensions.gen_random_bytes(24), 'hex'), true,
          nullif(p_device_id, ''))
  returning * into v_member;
  perform public._record_group_device_visits(v_group.id);
  return jsonb_build_object(
    'group_id', v_group.id,
    'group_token', v_group.token,
    'member_id', v_member.id,
    'member_token', v_member.member_token,
    'expires_at', v_group.expires_at,
    'resort_id', v_group.resort_id
  );
end;
$$;

-- Unchanged from the baseline except the _record_group_device_visits call.
create or replace function public.join_group(
  p_group_token text, p_name text, p_device_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group public.groups;
  v_member public.members;
  v_count int;
begin
  if p_name is null or length(trim(p_name)) < 1 or length(p_name) > 20 then
    return jsonb_build_object('error', 'invalid_name');
  end if;
  select * into v_group from public.groups
  where token = upper(trim(p_group_token));
  if v_group.id is null then
    return jsonb_build_object('error', 'group_not_found');
  end if;
  if v_group.expires_at <= now() then
    return jsonb_build_object('error', 'group_expired');
  end if;
  select count(*) into v_count from public.members where group_id = v_group.id;
  if v_count >= 30 then
    return jsonb_build_object('error', 'group_full');
  end if;
  insert into public.members (group_id, name, member_token, is_host, device_id)
  values (v_group.id, trim(p_name), encode(extensions.gen_random_bytes(24), 'hex'), false,
          nullif(p_device_id, ''))
  returning * into v_member;
  perform public._record_group_device_visits(v_group.id);
  return jsonb_build_object(
    'group_id', v_group.id,
    'group_token', v_group.token,
    'member_id', v_member.id,
    'member_token', v_member.member_token,
    'expires_at', v_group.expires_at,
    'resort_id', v_group.resort_id
  );
end;
$$;

-- Host ends the group now. Writes the group's stats row, then deletes
-- everything (as before).
create or replace function public.end_group(p_member_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_member public.members;
begin
  select * into v_member from public._member_by_token(p_member_token);
  if v_member.id is null then
    return jsonb_build_object('error', 'invalid_member');
  end if;
  if not v_member.is_host then
    return jsonb_build_object('error', 'not_host');
  end if;
  perform public._end_group_and_record(v_member.group_id);
  return jsonb_build_object('ok', true);
end;
$$;

-- ---------- 6. scheduled job (ADR-008) ----------

-- Daily at 21:17 UTC (06:17 JST). cron.schedule with a job name is an
-- upsert, so a replay keeps exactly one job.
select cron.schedule(
  'purge-ended-groups',
  '17 21 * * *',
  $$select public._purge_ended_groups()$$
);

notify pgrst, 'reload schema';
