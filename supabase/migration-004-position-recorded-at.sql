-- Yukiai migration 004: store the device's fix time for positions (H3).
-- Idempotent: safe to run more than once.
--
-- Before this migration update_position stamped every position with the
-- server's now(), so a fix sent late (after a dead zone, after the app
-- was suspended, or on a retry) looked brand new to friends. The client
-- now sends the time the fix was taken as p_recorded_at:
--   - it is clamped to now() at most (a device clock running ahead can
--     never make a position look newer than the server's present);
--   - it is stored in both positions.updated_at and
--     position_history.recorded_at (ADR-006 pruning uses recorded_at,
--     which now means "device fix time, clamped to now()");
--   - a fix that is not newer than the member's stored position is
--     ignored and reported as {ok: true, applied: false}.
-- p_recorded_at defaults to null, which means now(), so older app builds
-- that omit it keep working unchanged.
--
-- Deploy order: apply this migration BEFORE installing any app build
-- that sends p_recorded_at; a new client against the old function would
-- fail every position send.
--
-- The old 4-argument signature is dropped first so PostgREST sees
-- exactly one signature for update_position (same approach as 002).

drop function if exists public.update_position(
  text, double precision, double precision, double precision
);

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

-- ---------- grants (new signature only) ----------

grant execute on function public.update_position(
  text, double precision, double precision, double precision, timestamptz
) to anon;

notify pgrst, 'reload schema';
