# Yukiai

Ski resort friend meetup app (formerly "Ski Meetup")

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

## Development notes

- App name: "Yukiai" (formerly "Ski Meetup") — ski-resort friend meetup (合流） app.
  Plan and decisions live in Notion (事業リスト → スキー場フレンド位置共有アプリ）.
- Local environment (Muse VM): `flutter pub get`, `flutter analyze` and
  `flutter test` work, but `flutter build apk` cannot run there (sandbox
  network policy blocks the Java/Gradle toolchain). APK builds run in
  GitHub Actions (`.github/workflows/build-android.yml`); download the
  `yukiai-debug-apk` artifact from the Actions run.
- MVP scope: invite-link day groups, friend pins with freshness display
  ("○分前"), one meeting pin, 6 canned messages. No course/lift matching yet.

## Automatic PR review (Gemini)

`.github/workflows/gemini-review.yml` runs Gemini when a pull request is
opened and posts its review as a PR comment, so Muse
and Claude read the same review and fix only the valid points on the
branch. Gemini's approval alone never merges a PR. The workflow file is
identical to the one in the availability-sharing app's repository.

- Needs the repository secret `GEMINI_API_KEY` (a Google AI Studio API
  key), registered by the owner under Settings > Secrets and variables >
  Actions > New repository secret, never passed through chat. Without it
  the workflow skips with a notice and succeeds.
- Gemini gets the PR's purpose and background along with the diff, because
  the diff alone led to off-target findings. In one Gemini API request:
  1. the PR title, description and branch name;
  2. the issues it refers to (`#5` or `issue-5`, up to 5);
  3. background files listed in `.github/gemini-review/context-files.txt`
     (rules, plans, ADRs; edit that list to change what is sent);
  4. the full content of each changed file after the change, with line numbers;
  5. the diff.
  `REVIEW.md` at the repository root is appended to the system instruction
  as review criteria, so it does not need an entry in `context-files.txt`.
  Sizes are capped (diff 200,000 characters; background file 40,000 each,
  150,000 total; issue 20,000; changed file 60,000 each, 300,000 total), and
  Gemini is told when something was cut. Notion is not read, so put links and
  the key points of any plan the review needs in the PR description. The
  Gemini CLI agent that read files turn after turn hit the input-token quota,
  so it is not used. Gemini gets no GitHub token; a separate step posts the
  comment, with the tokens used.
- The model defaults to `gemini-4-neon` (Flash gave too many off-target
  findings); set the repository variable `GEMINI_MODEL` to change it.
- To review an existing PR: Actions > "Gemini PR review" > "Run workflow",
  with the PR number.
- To keep the API cost within the monthly cap of 3,000 yen, it runs
  automatically only when a non-draft PR is opened, or when a draft becomes
  ready for review and has no Gemini review yet. Pushes, reopens, drafts
  and docs-only changes (`*.md`, `docs/`) do not trigger it. To have a
  revised PR reviewed again, run it manually.
