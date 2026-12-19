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
  -- The public RPC API: the only functions anon may execute.
  v_rpcs text[] := array[
    'public.create_group(text, text, text)',
    'public.join_group(text, text, text)',
    'public.update_position(text, double precision, double precision, double precision, timestamptz)',
    'public.get_state(text)',
    'public.set_meeting_pin(text, double precision, double precision)',
    'public.clear_meeting_pin(text)',
    'public.send_message(text, int)',
    'public.remove_member(text, uuid)',
    'public.leave_group(text)',
    'public.end_group(text)'];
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
  if v_job.schedule is distinct from '17 3 * * *'
     or v_job.command not like '%public._prune_position_history()%'
     or v_job.command is null
     or v_job.active is not true then
    raise exception 'FAIL: prune job wrong: % / % / %',
      v_job.schedule, v_job.command, v_job.active;
  end if;

  -- ADR-008 purge job: exactly one, daily 21:17 UTC (06:17 JST).
  if (select count(*) from cron.job where jobname = 'purge-ended-groups') <> 1 then
    raise exception 'FAIL: expected exactly one purge-ended-groups cron job';
  end if;
  select schedule, command, active into v_job
  from cron.job where jobname = 'purge-ended-groups';
  if v_job.schedule is distinct from '17 21 * * *'
     or v_job.command not like '%public._purge_ended_groups()%'
     or v_job.command is null
     or v_job.active is not true then
    raise exception 'FAIL: purge job wrong: % / % / %',
      v_job.schedule, v_job.command, v_job.active;
  end if;

  -- ADR-008: raw history must survive member deletion (no FK to members).
  if exists (select 1 from pg_constraint
             where contype = 'f'
               and conrelid = 'public.position_history'::regclass
               and confrelid = 'public.members'::regclass) then
    raise exception 'FAIL: position_history still references members';
  end if;

  -- The ADR-008 tables and helpers are closed to service_role as well
  -- (production revokes it; a rebuilt database must match, Issue #13).
  select string_agg(format('%s %s', t, priv), ', ') into v_missing
  from unnest(array['device_visits', 'group_stats']) t
  cross join unnest(array['select', 'insert', 'update', 'delete', 'truncate',
                          'references', 'trigger']) priv
  where has_table_privilege('service_role', 'public.' || t, priv);
  if v_missing is not null then
    raise exception 'FAIL: service_role table privileges: %', v_missing;
  end if;
  select string_agg(f, ', ') into v_missing
  from unnest(array['public._group_day(timestamptz)',
                    'public._record_group_device_visits(uuid)',
                    'public._end_group_and_record(uuid)',
                    'public._purge_ended_groups()']) f
  where has_function_privilege('service_role', f, 'execute');
  if v_missing is not null then
    raise exception 'FAIL: service_role can execute: %', v_missing;
  end if;

  -- RLS on for every app table.
  select string_agg(t, ', ') into v_missing
  from unnest(array['resorts', 'groups', 'members', 'positions',
                    'position_history', 'meeting_pins', 'messages',
                    'device_visits', 'group_stats']) t
  where not exists (
    select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = t and c.relrowsecurity);
  if v_missing is not null then
    raise exception 'FAIL: RLS not enabled on: %', v_missing;
  end if;

  -- The RPC API is executable by anon.
  select string_agg(f, ', ') into v_missing
  from unnest(v_rpcs) f
  where not has_function_privilege('anon', f, 'execute');
  if v_missing is not null then
    raise exception 'FAIL: anon cannot execute: %', v_missing;
  end if;

  -- ...and nothing else in public: anon/authenticated must not execute
  -- internal helpers (_member_by_token, _prune_position_history, ...).
  -- Supabase's default privileges grant EXECUTE on new public functions
  -- to anon/authenticated directly, so "revoke ... from public" alone
  -- does not remove it. Extension-owned functions are ignored.
  select string_agg(format('%s: %s', r.rolname, p.oid::regprocedure), ', ')
    into v_missing
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  cross join (values ('anon'::name), ('authenticated'::name)) r(rolname)
  where n.nspname = 'public'
    and not exists (select 1 from pg_depend d
                    where d.classid = 'pg_proc'::regclass and d.objid = p.oid
                      and d.deptype = 'e')
    and has_function_privilege(r.rolname, p.oid, 'execute')
    and p.oid <> all (select f::regprocedure::oid from unnest(v_rpcs) f);
  if v_missing is not null then
    raise exception 'FAIL: non-RPC functions executable: %', v_missing;
  end if;

  -- Every SECURITY DEFINER function in public pins its search_path.
  select string_agg(p.oid::regprocedure::text, ', ') into v_missing
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.prosecdef
    and not exists (select 1 from unnest(p.proconfig) c
                    where c like 'search_path=%');
  if v_missing is not null then
    raise exception 'FAIL: security definer without pinned search_path: %', v_missing;
  end if;

  -- No table/view in public grants any privilege (table- or column-level)
  -- to anon/authenticated; RPCs are the only way in.
  select string_agg(format('%s %s %s', r, c.relname, priv), ', ') into v_missing
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  cross join unnest(array['anon', 'authenticated']::name[]) r
  cross join unnest(array['select', 'insert', 'update', 'delete', 'truncate',
                          'references', 'trigger']) priv
  where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
    and (has_table_privilege(r, c.oid, priv)
         or (priv in ('select', 'insert', 'update', 'references')
             and has_any_column_privilege(r, c.oid, priv)));
  if v_missing is not null then
    raise exception 'FAIL: table privileges granted: %', v_missing;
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
  if v_token is null or v_token !~ '^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{12}$' then
    raise exception 'FAIL: invite token format: %', v_token;
  end if;
  v_exp := (r->>'expires_at')::timestamptz;
  if v_exp is null or v_exp <= now() or v_exp > now() + interval '29 hours'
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
     or jsonb_array_length(r->'members') is distinct from 2
     or coalesce(r->'meeting_pin', 'null'::jsonb) = 'null'::jsonb
     or jsonb_array_length(r->'messages') is distinct from 1
     or (r->'messages'->0->>'code')::int is distinct from 3
     or r->'messages'->0->>'name' is distinct from 'Guest' then
    raise exception 'FAIL: get_state: %', r;
  end if;
  if not exists (
    select 1 from jsonb_array_elements(r->'members') m
    where m->>'name' = 'Guest' and (m->>'lat')::float8 = 36.7) then
    raise exception 'FAIL: guest position not in get_state: %', r;
  end if;

  -- Cleared pin: key present with JSON null (a missing key fails too).
  r := public.clear_meeting_pin(v_guest);
  if r->>'ok' is distinct from 'true'
     or public.get_state(v_guest)->'meeting_pin' is distinct from 'null'::jsonb then
    raise exception 'FAIL: clear_meeting_pin: %', r;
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
  perform set_config('smoke.exp', v_exp::text, true);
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
                           'position_history', 'meeting_pins', 'messages',
                           'device_visits', 'group_stats'] loop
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
                           'position_history', 'meeting_pins', 'messages',
                           'device_visits', 'group_stats'] loop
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
  if v_deleted is distinct from 1 then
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

-- ---------- 4b. device_visits from create/join (as postgres) ----------

do $$
declare
  v_day date := (now() at time zone 'Asia/Tokyo')::date;
begin
  -- The group's day is the JST creation date (expiry date minus one).
  if public._group_day(current_setting('smoke.exp')::timestamptz) is distinct from v_day then
    raise exception 'FAIL: _group_day(%) <> %',
      current_setting('smoke.exp'), v_day;
  end if;
  if (select count(*) from public.device_visits
      where (device_id, visit_date, resort_id) in
            (('dev-old', v_day, 'madarao'),
             ('dev-host', v_day, 'shiga_kogen'),
             ('dev-guest', v_day, 'shiga_kogen'))) <> 3
     or (select count(*) from public.device_visits) <> 3 then
    raise exception 'FAIL: device_visits after create/join: %',
      (select jsonb_agg(d) from public.device_visits d);
  end if;
  if exists (select 1 from public.group_stats) then
    raise exception 'FAIL: group_stats written before any group ended';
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
  if jsonb_array_length(public.get_state(v_host)->'members') is distinct from 1 then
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

-- ---------- 6. ADR-008: end_group stats, purge, device_visits (as postgres) ----------

-- 6a. end_group (section 5) wrote exactly one stats row; the guest's raw
-- history survived leave_group and end_group; a purge with no ended
-- group deletes nothing and does not count the ended group again.
do $$
declare
  v_guest_id uuid := current_setting('smoke.guest_id')::uuid;
  v_day date := (now() at time zone 'Asia/Tokyo')::date;
  v_n int;
begin
  if (select count(*) from public.group_stats) <> 1
     or not exists (select 1 from public.group_stats
                    where stat_date = v_day and resort_id = 'shiga_kogen'
                      and member_count = 1) then
    raise exception 'FAIL: end_group stats: %',
      (select jsonb_agg(s) from public.group_stats s);
  end if;
  if (select count(*) from public.position_history where member_id = v_guest_id) <> 2 then
    raise exception 'FAIL: raw history lost when the member left / group ended';
  end if;
  v_n := public._purge_ended_groups();
  if v_n <> 0 or (select count(*) from public.group_stats) <> 1 then
    raise exception 'FAIL: purge after end_group: deleted %, stats %',
      v_n, (select count(*) from public.group_stats);
  end if;
  -- The live 'Old' group is untouched.
  if (select count(*) from public.groups) <> 1 then
    raise exception 'FAIL: live group deleted by purge';
  end if;
end;
$$;

-- 6b. Same device + day + resort is one device_visits row (via the RPCs).
set local role anon;

do $$
declare
  r jsonb;
begin
  r := public.create_group('H2', 'dev-host', 'shiga_kogen');
  if r ? 'error' then raise exception 'FAIL: create_group H2: %', r; end if;
  perform set_config('smoke.h2', r->>'member_token', true);
  r := public.join_group(r->>'group_token', 'G2', 'dev-host');
  if r ? 'error' then raise exception 'FAIL: join_group G2: %', r; end if;
  r := public.create_group('H3', 'dev-host', 'madarao');
  if r ? 'error' then raise exception 'FAIL: create_group H3: %', r; end if;
end;
$$;

reset role;

do $$
declare
  v_day date := (now() at time zone 'Asia/Tokyo')::date;
begin
  if (select count(*) from public.device_visits
      where device_id = 'dev-host' and visit_date = v_day
        and resort_id = 'shiga_kogen') <> 1 then
    raise exception 'FAIL: duplicate device_visits for same device/day/resort';
  end if;
  if (select count(*) from public.device_visits where device_id = 'dev-host') <> 2 then
    raise exception 'FAIL: other resort not a separate device_visits row';
  end if;
end;
$$;

-- 6c. Backfill source and the purge: groups that ended on earlier days,
-- with members, positions, messages, meeting pin and raw history.
do $$
declare
  v_today date := (now() at time zone 'Asia/Tokyo')::date;
  -- Ended at 05:00 JST three days ago -> the group's day is today - 4.
  v_exp_a timestamptz := ((v_today - 3)::timestamp + interval '5 hours') at time zone 'Asia/Tokyo';
  -- Ended at 05:00 JST two days ago -> the group's day is today - 3.
  v_exp_b timestamptz := ((v_today - 2)::timestamp + interval '5 hours') at time zone 'Asia/Tokyo';
  v_a uuid; v_a2 uuid; v_b uuid;
  v_m1 uuid; v_m2 uuid;
  v_live int;
  v_hist int;
  v_stats int;
  v_n int;
begin
  insert into public.groups (token, expires_at, resort_id)
  values ('SMOKEAAAAAAA', v_exp_a, 'madarao') returning id into v_a;
  insert into public.groups (token, expires_at, resort_id)
  values ('SMOKEAAAAAA2', v_exp_a, 'madarao') returning id into v_a2;
  insert into public.groups (token, expires_at, resort_id)
  values ('SMOKEBBBBBBB', v_exp_b, 'madarao') returning id into v_b;

  -- Group A: dev-a twice (re-joined), one null and one '' device id.
  insert into public.members (group_id, name, member_token, is_host, device_id)
  values (v_a, 'A1', 'smoke-a1', true, 'dev-a') returning id into v_m1;
  insert into public.members (group_id, name, member_token, is_host, device_id)
  values (v_a, 'A2', 'smoke-a2', false, 'dev-a') returning id into v_m2;
  insert into public.members (group_id, name, member_token, is_host, device_id)
  values (v_a, 'A3', 'smoke-a3', false, null),
         (v_a, 'A4', 'smoke-a4', false, '');
  -- Group A2: same day and resort as A, same device.
  insert into public.members (group_id, name, member_token, is_host, device_id)
  values (v_a2, 'X1', 'smoke-x1', true, 'dev-a');
  -- Group B: the next day, same device.
  insert into public.members (group_id, name, member_token, is_host, device_id)
  values (v_b, 'B1', 'smoke-b1', true, 'dev-a');

  -- Backfill path (the migration runs this for every existing group).
  perform public._record_group_device_visits(v_a);
  perform public._record_group_device_visits(v_a2);
  perform public._record_group_device_visits(v_b);
  if (select count(*) from public.device_visits where device_id = 'dev-a') <> 2
     or not exists (select 1 from public.device_visits
                    where device_id = 'dev-a' and visit_date = v_today - 4
                      and resort_id = 'madarao')
     or not exists (select 1 from public.device_visits
                    where device_id = 'dev-a' and visit_date = v_today - 3
                      and resort_id = 'madarao')
     or exists (select 1 from public.device_visits
                where device_id is null or device_id = '') then
    raise exception 'FAIL: backfill device_visits: %',
      (select jsonb_agg(d) from public.device_visits d where device_id like 'dev-a%');
  end if;

  -- Session data of group A.
  insert into public.positions (member_id, lat, lng) values (v_m1, 36.8, 138.3);
  insert into public.messages (group_id, member_id, code) values (v_a, v_m1, 1);
  insert into public.meeting_pins (group_id, lat, lng, set_by) values (v_a, 36.8, 138.3, v_m1);
  insert into public.position_history (member_id, lat, lng, recorded_at)
  values (v_m1, 36.8, 138.3, now() - interval '3 days'),
         (v_m2, 36.8, 138.3, now() - interval '3 days');

  select count(*) into v_live from public.groups where expires_at > now();
  select count(*) into v_hist from public.position_history;
  select count(*) into v_stats from public.group_stats;

  v_n := public._purge_ended_groups();
  if v_n <> 3 then
    raise exception 'FAIL: purge deleted % groups, expected 3', v_n;
  end if;
  if exists (select 1 from public.groups where id in (v_a, v_a2, v_b))
     or exists (select 1 from public.members where group_id in (v_a, v_a2, v_b))
     or exists (select 1 from public.positions where member_id in (v_m1, v_m2))
     or exists (select 1 from public.messages where group_id = v_a)
     or exists (select 1 from public.meeting_pins where group_id = v_a) then
    raise exception 'FAIL: session data of ended groups survived the purge';
  end if;
  if (select count(*) from public.groups where expires_at > now()) <> v_live
     or exists (select 1 from public.groups where expires_at <= now()) then
    raise exception 'FAIL: purge touched live groups or left ended ones';
  end if;
  if (select count(*) from public.position_history) <> v_hist then
    raise exception 'FAIL: purge deleted raw position history';
  end if;
  -- Stats: one row per group, dated by the group's day (not today).
  if (select count(*) from public.group_stats) <> v_stats + 3
     or (select count(*) from public.group_stats
         where stat_date = v_today - 4 and resort_id = 'madarao') <> 2
     or not exists (select 1 from public.group_stats
                    where stat_date = v_today - 4 and member_count = 4)
     or not exists (select 1 from public.group_stats
                    where stat_date = v_today - 3 and member_count = 1) then
    raise exception 'FAIL: purge stats: %',
      (select jsonb_agg(s) from public.group_stats s);
  end if;
  -- device_visits survive group deletion.
  if (select count(*) from public.device_visits where device_id = 'dev-a') <> 2 then
    raise exception 'FAIL: device_visits lost with the group';
  end if;

  -- A second run counts nothing again.
  v_n := public._purge_ended_groups();
  if v_n <> 0 or (select count(*) from public.group_stats) <> v_stats + 3 then
    raise exception 'FAIL: second purge: deleted %, stats %',
      v_n, (select count(*) from public.group_stats);
  end if;
end;
$$;

-- 6d. device_visits retention: older than 400 days goes, 400 stays.
do $$
declare
  v_today date := (now() at time zone 'Asia/Tokyo')::date;
begin
  insert into public.device_visits (device_id, visit_date, resort_id)
  values ('dev-401', v_today - 401, 'madarao'),
         ('dev-400', v_today - 400, 'madarao');
  perform public._purge_ended_groups();
  if exists (select 1 from public.device_visits where device_id = 'dev-401')
     or not exists (select 1 from public.device_visits where device_id = 'dev-400') then
    raise exception 'FAIL: device_visits 400-day retention';
  end if;
end;
$$;

select 'smoke: all checks passed' as result;

rollback;
