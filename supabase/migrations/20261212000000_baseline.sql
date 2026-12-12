-- Yukiai baseline migration (2026-12-12).
--
-- What this is
--   The complete Yukiai database as it exists in production at the start
--   of the migration pipeline, recreated on an EMPTY Supabase database.
--   It replaces the hand-maintained supabase/legacy/schema.sql plus the
--   numbered legacy migrations 002-007 (kept unchanged in
--   supabase/legacy/ for history). Every later schema change is a new
--   file in supabase/migrations/, never an edit to this one.
--
-- How it was built
--   From legacy/schema.sql (which already folds in migrations 002-007),
--   cross-checked against each numbered migration in order. It holds the
--   FINAL state only: the drop-old-signature steps of 002/004/005 and the
--   "add column if not exists" upgrade paths are omitted, because on an
--   empty database there is nothing to upgrade. Contents: extensions,
--   7 tables (RLS on, no policies = deny all, table privileges revoked
--   from anon/authenticated), internal helpers, the public RPC API and
--   its anon grants, the ADR-006 pg_cron retention job, and the resorts
--   reference rows (madarao, shiga_kogen, tokyo_test).
--
-- How production treats it (repair marking)
--   Production already has all of this. It is NOT executed there: a
--   one-off workflow runs
--     supabase migration repair --status applied 20261212000000
--   which only writes the version into
--   supabase_migrations.schema_migrations (metadata; no DDL, no data
--   change, no downtime). That repair must happen BEFORE any deploy
--   workflow (`supabase db push`) exists, otherwise push would try to run
--   this file against production. CI proves it applies from zero.
--
-- Idempotency
--   Written so that re-running it is harmless (if not exists, create or
--   replace, on conflict do nothing, named cron.schedule upsert). This is
--   a safety net, not the plan: production gets it by repair marking.
--   CI replays it a second time on purpose to keep this property.

-- ---------- extensions ----------

-- gen_random_bytes() is called schema-qualified as extensions.* below;
-- on Supabase pgcrypto already lives in the "extensions" schema.
create extension if not exists pgcrypto with schema extensions;
-- pg_cron drives the ADR-006 position_history retention job (end of
-- file). It always installs into pg_catalog and creates the "cron" schema.
create extension if not exists pg_cron with schema pg_catalog;

-- ---------- tables ----------

-- One row per supported resort; id = the app's registry id
-- (lib/resorts.dart). A new resort needs a seed row in a new migration
-- before groups can be created there (create_group -> unknown_resort).
create table if not exists public.resorts (
  id text primary key check (id ~ '^[a-z0-9_]{2,32}$'),
  name text not null
);

create table if not exists public.groups (
  id uuid primary key default gen_random_uuid(),
  token text not null unique,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  -- The group's resort; joiners get it from join_group / get_state.
  resort_id text not null default 'madarao' references public.resorts(id)
);

create table if not exists public.members (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  name text not null,
  member_token text not null unique,
  is_host boolean not null default false,
  -- ADR-005: anonymous device ID (random UUID generated on-device) used
  -- only to measure repeat usage in aggregate. Null for older app builds.
  device_id text,
  created_at timestamptz not null default now()
);

create table if not exists public.positions (
  member_id uuid primary key references public.members(id) on delete cascade,
  lat double precision not null,
  lng double precision not null,
  accuracy double precision,
  updated_at timestamptz not null default now()
);

create table if not exists public.position_history (
  id bigint generated always as identity primary key,
  member_id uuid not null references public.members(id) on delete cascade,
  lat double precision not null,
  lng double precision not null,
  accuracy double precision,
  recorded_at timestamptz not null default now()
);
create index if not exists position_history_member_time
  on public.position_history (member_id, recorded_at);
-- Supports the ADR-006 age-based pruning delete.
create index if not exists position_history_recorded_at
  on public.position_history (recorded_at);

create table if not exists public.meeting_pins (
  group_id uuid primary key references public.groups(id) on delete cascade,
  lat double precision not null,
  lng double precision not null,
  set_by uuid references public.members(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete cascade,
  code int not null check (code between 1 and 6),
  created_at timestamptz not null default now()
);

-- ---------- lock the tables down (RPC-only access) ----------

-- RLS on with no policies denies every row to anon/authenticated; the
-- revoke removes table privileges as well. The app reaches data only
-- through the security-definer RPCs below.
alter table public.resorts enable row level security;
alter table public.groups enable row level security;
alter table public.members enable row level security;
alter table public.positions enable row level security;
alter table public.position_history enable row level security;
alter table public.meeting_pins enable row level security;
alter table public.messages enable row level security;

revoke all on public.resorts, public.groups, public.members, public.positions,
  public.position_history, public.meeting_pins, public.messages
  from anon, authenticated;

-- ---------- reference data ----------

-- name = the registry shortName (madarao, shiga_kogen); tokyo_test keeps
-- its full registry name so it is recognisable as a test entry.
insert into public.resorts (id, name) values
  ('madarao', '斑尾高原'),
  ('shiga_kogen', '志賀高原'),
  ('tokyo_test', '東京（テスト）')
on conflict (id) do nothing;

-- ---------- internal helpers (NOT exposed as API) ----------

create or replace function public._gen_token(n int)
returns text
language sql
volatile
as $$
  select string_agg(substr('ABCDEFGHJKMNPQRSTUVWXYZ23456789',
                           1 + (get_byte(extensions.gen_random_bytes(1), 0) % 31), 1), '')
  from generate_series(1, n);
$$;

create or replace function public._member_by_token(p_token text)
returns public.members
language sql
stable
security definer
set search_path = public
as $$
  select m.* from public.members m where m.member_token = p_token;
$$;

create or replace function public._group_alive(p_group_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.groups g
    where g.id = p_group_id and g.expires_at > now()
  );
$$;

-- ADR-006: delete raw position history older than 30 days. Run daily by
-- the pg_cron job at the end of this file; returns the rows deleted.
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

revoke execute on function public._gen_token(int) from public;
revoke execute on function public._member_by_token(text) from public;
revoke execute on function public._group_alive(uuid) from public;
revoke execute on function public._prune_position_history() from public;

-- ---------- public RPC API ----------

-- Create a group; caller becomes its host. Group ends next morning
-- 05:00 JST. p_device_id is optional so older app builds keep working
-- (ADR-005). p_resort_id defaults to 'madarao' so builds that omit it
-- keep working; an id that is null or not in resorts is rejected as
-- unknown_resort.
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

-- Join a group with its invite token.
-- p_device_id is optional so older app builds keep working (ADR-005).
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

-- Send my current position (also archived to history, max 1 row / 30 s).
-- p_recorded_at is the time the fix was taken on the device; it is
-- clamped to now() and stored in both tables, and a fix not newer than
-- the stored position is ignored (applied: false). It is optional so
-- older app builds keep working (null = now()).
create or replace function public.update_position(
  p_member_token text, p_lat double precision, p_lng double precision,
  p_accuracy double precision default null,
  p_recorded_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_member public.members;
  v_at timestamptz;
  v_cur timestamptz;
  v_last timestamptz;
begin
  select * into v_member from public._member_by_token(p_member_token);
  if v_member.id is null then
    return jsonb_build_object('error', 'invalid_member');
  end if;
  if not public._group_alive(v_member.group_id) then
    return jsonb_build_object('error', 'group_expired');
  end if;
  if p_lat is null or p_lng is null
     or p_lat < -90 or p_lat > 90 or p_lng < -180 or p_lng > 180 then
    return jsonb_build_object('error', 'invalid_position');
  end if;
  -- Device fix time, never later than the server's now().
  v_at := least(coalesce(p_recorded_at, now()), now());
  select updated_at into v_cur from public.positions
  where member_id = v_member.id
  for update;
  if v_cur is not null and v_at <= v_cur then
    -- Older than (or same as) the stored position: ignore it.
    return jsonb_build_object('ok', true, 'applied', false);
  end if;
  insert into public.positions (member_id, lat, lng, accuracy, updated_at)
  values (v_member.id, p_lat, p_lng, p_accuracy, v_at)
  on conflict (member_id) do update
    set lat = excluded.lat, lng = excluded.lng,
        accuracy = excluded.accuracy, updated_at = excluded.updated_at;
  select max(recorded_at) into v_last from public.position_history
  where member_id = v_member.id;
  if v_last is null or v_last < v_at - interval '30 seconds' then
    insert into public.position_history (member_id, lat, lng, accuracy, recorded_at)
    values (v_member.id, p_lat, p_lng, p_accuracy, v_at);
  end if;
  return jsonb_build_object('ok', true, 'applied', true);
end;
$$;

-- Full state for my group: members + latest positions, meeting pin, messages.
create or replace function public.get_state(p_member_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_member public.members;
  v_group public.groups;
begin
  select * into v_member from public._member_by_token(p_member_token);
  if v_member.id is null then
    return jsonb_build_object('error', 'invalid_member');
  end if;
  select * into v_group from public.groups where id = v_member.group_id;
  return jsonb_build_object(
    'group_id', v_group.id,
    'group_token', v_group.token,
    'expires_at', v_group.expires_at,
    'resort_id', v_group.resort_id,
    'me', jsonb_build_object('member_id', v_member.id, 'is_host', v_member.is_host),
    'members', coalesce((
      select jsonb_agg(jsonb_build_object(
        'member_id', m.id, 'name', m.name, 'is_host', m.is_host,
        'lat', p.lat, 'lng', p.lng, 'accuracy', p.accuracy,
        'updated_at', p.updated_at
      ) order by m.created_at)
      from public.members m
      left join public.positions p on p.member_id = m.id
      where m.group_id = v_group.id
    ), '[]'::jsonb),
    'meeting_pin', (
      select jsonb_build_object(
        'lat', mp.lat, 'lng', mp.lng, 'set_by', mp.set_by,
        'updated_at', mp.updated_at)
      from public.meeting_pins mp where mp.group_id = v_group.id
    ),
    'messages', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', msg.id, 'member_id', msg.member_id, 'name', mm.name,
        'code', msg.code, 'created_at', msg.created_at
      ) order by msg.created_at desc)
      from (
        select * from public.messages
        where group_id = v_group.id
        order by created_at desc limit 20
      ) msg
      join public.members mm on mm.id = msg.member_id
    ), '[]'::jsonb)
  );
end;
$$;

-- Place or move the meeting pin (any member).
create or replace function public.set_meeting_pin(
  p_member_token text, p_lat double precision, p_lng double precision
)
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
  if not public._group_alive(v_member.group_id) then
    return jsonb_build_object('error', 'group_expired');
  end if;
  insert into public.meeting_pins (group_id, lat, lng, set_by, updated_at)
  values (v_member.group_id, p_lat, p_lng, v_member.id, now())
  on conflict (group_id) do update
    set lat = excluded.lat, lng = excluded.lng,
        set_by = excluded.set_by, updated_at = excluded.updated_at;
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.clear_meeting_pin(p_member_token text)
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
  delete from public.meeting_pins where group_id = v_member.group_id;
  return jsonb_build_object('ok', true);
end;
$$;

-- Send one of the 6 canned messages (code 1..6).
create or replace function public.send_message(p_member_token text, p_code int)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_member public.members;
  v_id uuid;
begin
  select * into v_member from public._member_by_token(p_member_token);
  if v_member.id is null then
    return jsonb_build_object('error', 'invalid_member');
  end if;
  if not public._group_alive(v_member.group_id) then
    return jsonb_build_object('error', 'group_expired');
  end if;
  if p_code is null or p_code < 1 or p_code > 6 then
    return jsonb_build_object('error', 'invalid_code');
  end if;
  insert into public.messages (group_id, member_id, code)
  values (v_member.group_id, v_member.id, p_code)
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

-- Host removes another member.
create or replace function public.remove_member(
  p_member_token text, p_target_member_id uuid
)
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
  delete from public.members
  where id = p_target_member_id and group_id = v_member.group_id;
  return jsonb_build_object('ok', true);
end;
$$;

-- Leave the group myself.
create or replace function public.leave_group(p_member_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.members where member_token = p_member_token;
  return jsonb_build_object('ok', true);
end;
$$;

-- Host ends the group now (deletes everything).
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
  delete from public.groups where id = v_member.group_id;
  return jsonb_build_object('ok', true);
end;
$$;

-- ---------- expose ONLY the RPC functions to the API ----------

grant execute on function public.create_group(text, text, text) to anon;
grant execute on function public.join_group(text, text, text) to anon;
grant execute on function public.update_position(text, double precision, double precision, double precision, timestamptz) to anon;
grant execute on function public.get_state(text) to anon;
grant execute on function public.set_meeting_pin(text, double precision, double precision) to anon;
grant execute on function public.clear_meeting_pin(text) to anon;
grant execute on function public.send_message(text, int) to anon;
grant execute on function public.remove_member(text, uuid) to anon;
grant execute on function public.leave_group(text) to anon;
grant execute on function public.end_group(text) to anon;

-- ---------- scheduled jobs (ADR-006) ----------

-- Daily at 03:17 UTC (12:17 JST, after the 05:00 JST group expiry):
-- prune position_history rows older than 30 days. cron.schedule with a
-- job name is an upsert, so a replay keeps exactly one job.
select cron.schedule(
  'prune-position-history',
  '17 3 * * *',
  $$select public._prune_position_history()$$
);

notify pgrst, 'reload schema';
