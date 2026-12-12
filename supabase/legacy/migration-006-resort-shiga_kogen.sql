-- Yukiai migration 006: seed the Shiga Kogen resort.
-- Idempotent: safe to run more than once.
--
-- Shiga plan step G7. Adds the registry id 'shiga_kogen' (lib/resorts.dart,
-- the 15-area ski-connected cluster: central + 焼額山 + 奥志賀) to
-- public.resorts so create_group accepts it. name holds the registry
-- shortName, like the madarao seed in migration 005.
--
-- Deploy order: apply this migration BEFORE any app build whose registry
-- contains shiga_kogen ships; otherwise creating a Shiga group returns
-- {error: 'unknown_resort'}. Older builds are unaffected (they never send
-- this id; joining a Shiga group shows their unknown-resort dialog).
--
-- No personal data (ADR-005); no schema or function change.

insert into public.resorts (id, name)
values ('shiga_kogen', '志賀高原')
on conflict (id) do nothing;
