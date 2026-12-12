-- Internal helpers must not be callable by the API roles.
--
-- The baseline revokes EXECUTE on the _-prefixed helpers from PUBLIC
-- only. Supabase's default privileges in schema public also grant
-- EXECUTE on every new function directly to anon and authenticated, so
-- those direct grants survive and PostgREST exposes the helpers as
-- /rpc/_member_by_token, /rpc/_prune_position_history, etc.
-- Revoking a privilege that is not held is a no-op, so this is safe on
-- any database. supabase/tests/smoke.sql asserts the resulting
-- allowlist (anon executes exactly the 10 RPCs, nothing else in public).

revoke execute on function public._gen_token(int) from anon, authenticated;
revoke execute on function public._member_by_token(text) from anon, authenticated;
revoke execute on function public._group_alive(uuid) from anon, authenticated;
revoke execute on function public._prune_position_history() from anon, authenticated;
