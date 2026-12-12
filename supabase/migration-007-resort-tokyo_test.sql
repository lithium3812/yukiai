-- Yukiai migration 007: seed the dev-only Tokyo test area.
-- Idempotent: safe to run more than once.
--
-- Adds the registry id 'tokyo_test' (lib/resorts.dart, kTokyoTest) to
-- public.resorts so create_group accepts it. The entry is compiled into
-- DEV_PANEL builds only (Codemagic ios-testflight-tuning), for
-- field-testing pins and messages far from any ski resort. Production
-- builds never offer it; joining a tokyo_test group from one shows the
-- unknown-resort dialog.
--
-- Note: name holds the registry name 「東京（テスト）」, not the shortName
-- 「東京」 as in migrations 005/006, so the row is recognisable as a test
-- entry in the database.
--
-- Deploy order: apply this migration BEFORE a DEV_PANEL build containing
-- tokyo_test is used to create a Tokyo group; otherwise creating one
-- returns {error: 'unknown_resort'}.
--
-- No personal data (ADR-005); no schema or function change.

insert into public.resorts (id, name)
values ('tokyo_test', '東京（テスト）')
on conflict (id) do nothing;
