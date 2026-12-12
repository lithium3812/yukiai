-- Yukiai DB smoke tests (CI / local only; NEVER run against production).
--
-- Run after the migrations were applied to an empty local database:
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/smoke.sql
-- Connect as the local "postgres" role (it can SET ROLE anon/authenticated).
-- Everything runs in one transaction that is rolled back at the end, so
-- the file can be re-run. Any failed check raises 'FAIL: ...' and, with
-- ON_ERROR_STOP, makes psql exit non-zero.

begin;

-- ---------- 1. structure (as postgres) ----------

do $$
declare
  v_missing text;
  v_job record;
begin
  -- Reference rows from the baseline.
  if (select count(*) from public.resorts
      where (id, name) in (('madarao', '斑尾高原'),
                           ('shiga_kogen', '志賀高原'),
                           ('tokyo_test', '東京（テスト）'))) <> 3 then
    raise exception 'FAIL: resorts reference rows missing or renamed';
  end if;

  -- Extensions.
  select string_agg(e, ', ') into v_missing
  from unnest(array['pgcrypto', 'pg_cron']) e
  where not exists (select 1 from pg_extension x where x.extname = e);
  if v_missing is not null then
    raise exception 'FAIL: extensions missing: %', v_missing;
  end if;

  -- ADR-006 retention job: exactly one, daily 03:17 UTC.
  if (select count(*) from cron.job where jobname = 'prune-position-history') <> 1 then
    raise exception 'FAIL: expected exactly one prune-position-history cron job';
  end if;
  select schedule, command, active into v_job
  from cron.job where jobname = 'prune-position-history';
  if v_job.schedule <> '17 3 * * *'
     or v_job.command not like '%public._prune_position_history()%'
     or not v_job.active then
    raise exception 'FAIL: prune job wrong: % / % / %',
      v_job.schedule, v_job.command, v_job.active;
  end if;

  -- RLS on for every app table.
  select string_agg(t, ', ') into v_missing
  from unnest(array['resorts', 'groups', 'members', 'positions',
                    'position_history', 'meeting_pins', 'messages']) t
  where not exists (
    select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = t and c.relrowsecurity);
  if v_missing is not null then
    raise exception 'FAIL: RLS not enabled on: %', v_missing;
  end if;

  -- The RPC API is executable by anon.
  select string_agg(f, ', ') into v_missing
  from unnest(array[
    'public.create_group(text, text, text)',
    'public.join_group(text, text, text)',
    'public.update_position(text, double precision, double precision, double precision, timestamptz)',
    'public.get_state(text)',
    'public.set_meeting_pin(text, double precision, double precision)',
    'public.clear_meeting_pin(text)',
    'public.send_message(text, int)',
    'public.remove_member(text, uuid)',
    'public.leave_group(text)',
    'public.end_group(text)']) f
  where not has_function_privilege('anon', f, 'execute');
  if v_missing is not null then
    raise exception 'FAIL: anon cannot execute: %', v_missing;
  end if;

  -- One signature per RPC (PostgREST must not see overloads).
  select string_agg(proname, ', ') into v_missing
  from (
    select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('create_group', 'join_group', 'update_position', 'get_state',
                        'set_meeting_pin', 'clear_meeting_pin', 'send_message',
                        'remove_member', 'leave_group', 'end_group')
    group by p.proname having count(*) > 1
  ) d;
  if v_missing is not null then
    raise exception 'FAIL: overloaded RPCs: %', v_missing;
  end if;
end;
$$;

-- ---------- 2. RPC flow (as anon, like the app) ----------

set local role anon;

do $$
declare
  r jsonb;
  v_host text;
  v_guest text;
  v_token text;
  v_guest_id uuid;
  v_exp timestamptz;
begin
  -- create_group: validation.
  r := public.create_group('');
  if r->>'error' is distinct from 'invalid_name' then
    raise exception 'FAIL: empty name: %', r;
  end if;
  r := public.create_group('Host', null, 'no_such_resort');
  if r->>'error' is distinct from 'unknown_resort' then
    raise exception 'FAIL: unknown resort: %', r;
  end if;
  r := public.create_group('Host', null, null);
  if r->>'error' is distinct from 'unknown_resort' then
    raise exception 'FAIL: null resort: %', r;
  end if;

  -- create_group: default resort for pre-005 callers (named args only).
  r := public.create_group(p_name => 'Old', p_device_id => 'dev-old');
  if r ? 'error' or r->>'resort_id' is distinct from 'madarao' then
    raise exception 'FAIL: default resort: %', r;
  end if;

  -- create_group: happy path.
  r := public.create_group('Host', 'dev-host', 'shiga_kogen');
  if r ? 'error' or r->>'resort_id' is distinct from 'shiga_kogen' then
    raise exception 'FAIL: create_group: %', r;
  end if;
  v_token := r->>'group_token';
  v_host := r->>'member_token';
  if v_token !~ '^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{12}$' then
    raise exception 'FAIL: invite token format: %', v_token;
  end if;
  v_exp := (r->>'expires_at')::timestamptz;
  if v_exp <= now() or v_exp > now() + interval '29 hours'
     or extract(hour from v_exp at time zone 'Asia/Tokyo') <> 5
     or extract(minute from v_exp at time zone 'Asia/Tokyo') <> 0 then
    raise exception 'FAIL: expiry is not the next 05:00 JST: %', v_exp;
  end if;

  -- join_group: token is trimmed and upper-cased; carries the resort.
  r := public.join_group('NOPE00000000', 'Guest');
  if r->>'error' is distinct from 'group_not_found' then
    raise exception 'FAIL: unknown invite: %', r;
  end if;
  r := public.join_group('  ' || lower(v_token) || ' ', 'Guest', 'dev-guest');
  if r ? 'error' or r->>'resort_id' is distinct from 'shiga_kogen'
     or r->>'group_token' is distinct from v_token then
    raise exception 'FAIL: join_group: %', r;
  end if;
  v_guest := r->>'member_token';
  v_guest_id := (r->>'member_id')::uuid;

  -- update_position: applied, stale ignored, invalid rejected.
  r := public.update_position(v_guest, 36.7, 138.5, 5.0, now() - interval '10 seconds');
  if r->>'applied' is distinct from 'true' then
    raise exception 'FAIL: update_position: %', r;
  end if;
  r := public.update_position(v_guest, 36.8, 138.6, 5.0, now() - interval '1 minute');
  if r->>'applied' is distinct from 'false' then
    raise exception 'FAIL: stale fix not ignored: %', r;
  end if;
  r := public.update_position(v_guest, 91, 138.6);
  if r->>'error' is distinct from 'invalid_position' then
    raise exception 'FAIL: invalid lat: %', r;
  end if;
  r := public.update_position('bogus', 36.7, 138.5);
  if r->>'error' is distinct from 'invalid_member' then
    raise exception 'FAIL: bogus member token: %', r;
  end if;

  -- Pin and messages.
  r := public.set_meeting_pin(v_host, 36.71, 138.51);
  if r->>'ok' is distinct from 'true' then
    raise exception 'FAIL: set_meeting_pin: %', r;
  end if;
  r := public.send_message(v_guest, 3);
  if r->>'ok' is distinct from 'true' then
    raise exception 'FAIL: send_message: %', r;
  end if;
  r := public.send_message(v_guest, 7);
  if r->>'error' is distinct from 'invalid_code' then
    raise exception 'FAIL: message code 7: %', r;
  end if;

  -- get_state sees all of it.
  r := public.get_state(v_host);
  if r ? 'error'
     or r->>'resort_id' is distinct from 'shiga_kogen'
     or (r->'me'->>'is_host')::boolean is not true
     or jsonb_array_length(r->'members') <> 2
     or r->'meeting_pin' = 'null'::jsonb
     or jsonb_array_length(r->'messages') <> 1
     or (r->'messages'->0->>'code')::int <> 3
     or r->'messages'->0->>'name' is distinct from 'Guest' then
    raise exception 'FAIL: get_state: %', r;
  end if;
  if not exists (
    select 1 from jsonb_array_elements(r->'members') m
    where m->>'name' = 'Guest' and (m->>'lat')::float8 = 36.7) then
    raise exception 'FAIL: guest position not in get_state: %', r;
  end if;

  r := public.clear_meeting_pin(v_guest);
  if public.get_state(v_guest)->'meeting_pin' <> 'null'::jsonb then
    raise exception 'FAIL: clear_meeting_pin';
  end if;

  -- Host-only actions.
  r := public.end_group(v_guest);
  if r->>'error' is distinct from 'not_host' then
    raise exception 'FAIL: guest ended group: %', r;
  end if;
  r := public.remove_member(v_guest, v_guest_id);
  if r->>'error' is distinct from 'not_host' then
    raise exception 'FAIL: guest removed member: %', r;
  end if;

  perform set_config('smoke.host', v_host, true);
  perform set_config('smoke.guest', v_guest, true);
  perform set_config('smoke.guest_id', v_guest_id::text, true);
end;
$$;

-- ---------- 3. anon/authenticated cannot touch tables directly ----------

do $$
declare
  t text;
begin
  foreach t in array array['resorts', 'groups', 'members', 'positions',
                           'position_history', 'meeting_pins', 'messages'] loop
    begin
      execute format('select count(*) from public.%I', t);
      raise exception 'FAIL: anon can read public.%', t;
    exception when insufficient_privilege then
      null;
    end;
    begin
      execute format('delete from public.%I where false', t);
      raise exception 'FAIL: anon can delete from public.%', t;
    exception when insufficient_privilege then
      null;
    end;
  end loop;
end;
$$;

reset role;
set local role authenticated;

do $$
declare
  t text;
begin
  foreach t in array array['resorts', 'groups', 'members', 'positions',
                           'position_history', 'meeting_pins', 'messages'] loop
    begin
      execute format('select count(*) from public.%I', t);
      raise exception 'FAIL: authenticated can read public.%', t;
    exception when insufficient_privilege then
      null;
    end;
  end loop;
end;
$$;

reset role;

-- ---------- 4. ADR-006 pruning (as postgres) ----------

do $$
declare
  v_guest_id uuid := current_setting('smoke.guest_id')::uuid;
  v_deleted int;
begin
  insert into public.position_history (member_id, lat, lng, recorded_at)
  values (v_guest_id, 36.0, 138.0, now() - interval '31 days'),
         (v_guest_id, 36.0, 138.0, now() - interval '29 days');
  v_deleted := public._prune_position_history();
  if v_deleted <> 1 then
    raise exception 'FAIL: prune deleted % rows, expected 1', v_deleted;
  end if;
  if exists (select 1 from public.position_history
             where recorded_at < now() - interval '30 days') then
    raise exception 'FAIL: rows older than 30 days survived pruning';
  end if;
  -- The 29-day row and the fresh row from update_position remain.
  if (select count(*) from public.position_history where member_id = v_guest_id) <> 2 then
    raise exception 'FAIL: prune removed rows younger than 30 days';
  end if;
end;
$$;

-- ---------- 5. leaving and ending (as anon) ----------

set local role anon;

do $$
declare
  r jsonb;
  v_host text := current_setting('smoke.host');
  v_guest text := current_setting('smoke.guest');
begin
  r := public.leave_group(v_guest);
  if r->>'ok' is distinct from 'true'
     or public.get_state(v_guest)->>'error' is distinct from 'invalid_member' then
    raise exception 'FAIL: leave_group: %', r;
  end if;
  if jsonb_array_length(public.get_state(v_host)->'members') <> 1 then
    raise exception 'FAIL: guest still listed after leaving';
  end if;
  r := public.end_group(v_host);
  if r->>'ok' is distinct from 'true'
     or public.get_state(v_host)->>'error' is distinct from 'invalid_member' then
    raise exception 'FAIL: end_group: %', r;
  end if;
end;
$$;

reset role;

select 'smoke: all checks passed' as result;

rollback;
