-- Ski Meetup migration 002: ADR-005 device-based anonymous ID.
-- Idempotent: safe to run more than once.
--
-- Adds a nullable device_id column to members and teaches create_group /
-- join_group to accept an OPTIONAL p_device_id (default null) and store
-- it on the member row they create. The old function signatures are
-- dropped first so PostgREST sees exactly one signature per RPC; calls
-- that omit p_device_id (older app builds) resolve to the new functions
-- via the default and keep working.

-- ---------- column ----------

alter table public.members add column if not exists device_id text;

-- ---------- create_group ----------

drop function if exists public.create_group(text);

create or replace function public.create_group(
  p_name text, p_device_id text default null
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
  v_expires := (date_trunc('day', now() at time zone 'Asia/Tokyo')
                + interval '29 hours') at time zone 'Asia/Tokyo';
  insert into public.groups (token, expires_at)
  values (public._gen_token(12), v_expires)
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
    'expires_at', v_group.expires_at
  );
end;
$$;

-- ---------- join_group ----------

drop function if exists public.join_group(text, text);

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
    'expires_at', v_group.expires_at
  );
end;
$$;

-- ---------- grants (new signatures only) ----------

grant execute on function public.create_group(text, text) to anon;
grant execute on function public.join_group(text, text, text) to anon;

notify pgrst, 'reload schema';
