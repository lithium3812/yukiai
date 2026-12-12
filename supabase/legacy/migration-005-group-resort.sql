-- Yukiai migration 005: every group belongs to a resort.
-- Idempotent: safe to run more than once.
--
-- Multi-resort groundwork (resort-selection plan step R2). The resort is
-- a server-side property of the group, so a joiner never chooses one:
-- join_group and get_state return the group's resort_id.
--
--   - public.resorts: one row per supported resort (id = the app's
--     registry id in lib/resorts.dart). A new resort needs a seed row
--     here (a new migration) before any app build can create groups
--     there; create_group rejects ids not in this table.
--   - groups.resort_id: FK to resorts, default 'madarao'. Existing rows
--     get 'madarao' through the default (all groups so far were Madarao).
--   - create_group gains p_resort_id (default 'madarao') and returns
--     resort_id. An id that is null or not in resorts returns
--     {error: 'unknown_resort'}.
--   - join_group and get_state add resort_id to their result (no
--     signature change).
--
-- No personal data: resort_id describes the group's place, not a person
-- (ADR-005). groups rows are not touched by the 30-day position-history
-- purge (ADR-006 unchanged).
--
-- Backward compatible: older app builds call create_group with named
-- args (p_name, p_device_id) only; PostgREST resolves that call to the
-- new 3-argument function through the default and they keep creating
-- Madarao groups. Older builds ignore the extra resort_id key.
--
-- Deploy order: apply this migration BEFORE installing any app build
-- that sends p_resort_id; a new client against the old function would
-- fail every create.
--
-- The old 2-argument create_group signature is dropped first so
-- PostgREST sees exactly one signature (same approach as 002 and 004).
-- Everything runs in one transaction, so there is no moment where
-- create_group does not exist.

begin;

-- ---------- resorts ----------

create table if not exists public.resorts (
  id text primary key check (id ~ '^[a-z0-9_]{2,32}$'),
  name text not null
);

insert into public.resorts (id, name)
values ('madarao', '斑尾高原')
on conflict (id) do nothing;

alter table public.resorts enable row level security;
revoke all on public.resorts from anon, authenticated;

-- ---------- groups.resort_id ----------

alter table public.groups
  add column if not exists resort_id text not null default 'madarao'
  references public.resorts(id);

-- ---------- create_group ----------

drop function if exists public.create_group(text, text);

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
  values (v_group.id, trim(p_name),
          encode(extensions.gen_random_bytes(24), 'hex'), true,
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

-- ---------- join_group (signature unchanged) ----------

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
  values (v_group.id, trim(p_name),
          encode(extensions.gen_random_bytes(24), 'hex'), false,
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

-- ---------- get_state (signature unchanged) ----------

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

-- ---------- grants (new create_group signature) ----------

grant execute on function public.create_group(text, text, text) to anon;

commit;

notify pgrst, 'reload schema';
