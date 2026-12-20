# UI tests (Maestro)

End-to-end tests of the real debug app on an Android emulator. They run in
`.github/workflows/e2e-android.yml` on pull requests that touch the app or
the database, and manually. Plan and decisions: Notion
"実装計画：UIテストの自動化（Maestro）" and Issue #18.

- `flows/`: one file per user flow (create a group, join by invite code,
  location denied). Maestro runs every file in this folder.
- `subflows/`: shared steps called from flows (not run on their own).
- `scripts/create_test_group.sh`: creates the group the join flow uses, on
  the local Supabase stack only (refuses any non-local URL).
- `scripts/run_android.sh`: installs the APK, puts the emulator at
  Madarao, runs the flows with one retry, and reports a pass that needed
  the retry as flaky.

The backend is a throwaway local Supabase stack started in the job from
`supabase/migrations/`. Never point these tests at production.

Elements are found by their visible Japanese text, or, where text is
ambiguous, by a Semantics `identifier` named by purpose (`name-field`,
`create-group-button`, `invite-code-field`, `join-group-button` in
`lib/home_page.dart`). Keep identifiers few; `test/home_page_test.dart`
checks they stay on the right controls.

Not a required check: the results inform the merge decision.
