# Review instructions

Review-only rules for this repository. Project context and hard constraints live in
`CLAUDE.md` and `.claude/rules/`; this file says what to flag, at what severity,
and what to skip.

## What severity means here

- High: breaks behavior for users, leaks or exposes data, weakens access rules
  (RLS policies, RPC grants), loses data, or makes a migration unsafe to apply
  or impossible to roll forward. A change that weakens the access rules in
  `CLAUDE.md` / `.claude/rules/supabase.md` is always High.
- Medium: a bug in an edge case, missing tests for changed behavior, or a change
  that makes a documented rule or ADR stale.
- Low: everything else worth mentioning. Report at most three Low findings per
  review; drop the rest rather than listing them.

## Always check

The facts behind these checks live in `CLAUDE.md` (Hard constraints) and
`.claude/rules/supabase.md`; read them there. Here is only how review treats them.

- Personal data: flag any identifier other than the on-device UUID.
- Database changes: flag edits to a merged migration, any change under
  `supabase/legacy/**`, DDL outside `supabase/migrations/`, and destructive
  statements without a `-- destructive-approved: <reason>` header.
- Group expiry and the group's resort: flag any change that breaks either
  rule as `CLAUDE.md` states it.
- Secrets committed to the repo. The publishable key in `lib/config.dart` is
  not a finding.
- Tests for changed behavior, especially around access rules and migrations.
- Test deletion, weakening, or changed expected values (removed or skipped
  tests, loosened assertions, lowered counts or thresholds). Flag each one and
  ask the PR to say why; a change that makes a failing check pass without
  fixing the cause is High.

## Skip

- Generated files, lockfiles, and vendored code: `assets/**`, `tool/raw/**`,
  `pubspec.lock`.
- Formatting and lint issues that CI already enforces.
- Style preferences that do not hide a bug.
- Intentional values documented in `CLAUDE.md` (Distribution, tuned values).
  Do not flag them as inconsistencies with older ADRs; flag only if the change
  contradicts the current documented values.

## Evidence

- Every finding names `path:line` in the changed code and states what happens
  at runtime. Behavior claims need a citation in the source, not an inference
  from a name.
- Check findings against the full changed files, not only the diff. Do not
  report guesses about code you were not given; say what to check instead.
- Tag findings that pre-date this PR as pre-existing, so they are not charged
  to this change.
