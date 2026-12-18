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

- Personal data: no names, emails, accounts, or advertising IDs anywhere. The
  only identifier is the on-device random UUID.
- Database changes only through new files in `supabase/migrations/`. Flag edits
  to a merged migration, any change under `supabase/legacy/**` (frozen history),
  DDL outside migrations, and destructive statements
  without a `-- destructive-approved: <reason>` header.
- Group expiry (next morning 05:00 JST, computed server-side) and the rule
  that a group carries its resort; joiners never choose one.
- Secrets committed to the repo. The publishable key in `lib/config.dart` is
  public by design and is not a finding.
- Tests for changed behavior, especially around access rules and migrations.

## Skip

- Generated files, lockfiles, and vendored code: `assets/**`, `tool/raw/**`,
  `pubspec.lock`.
- Formatting and lint issues that CI already enforces.
- Style preferences that do not hide a bug.
- Intentional values documented in `CLAUDE.md` (for example piste fill alpha
  up to 0.40 and hatch alpha 0.80 at their slider maximums). Do not flag them
  as inconsistencies with older ADRs; flag only if the change contradicts the
  current documented values.

## Evidence

- Every finding names `path:line` in the changed code and states what happens
  at runtime. Behavior claims need a citation in the source, not an inference
  from a name.
- Check findings against the full changed files, not only the diff. Do not
  report guesses about code you were not given; say what to check instead.
- Tag findings that pre-date this PR as pre-existing, so they are not charged
  to this change.
