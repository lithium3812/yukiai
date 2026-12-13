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
- Gemini reads the PR title and description, the diff, `CLAUDE.md`,
  `README.md`, and other repository files when needed. It gets read-only
  tools and no GitHub token; a separate step posts the comment.
- To review an existing PR: Actions > "Gemini PR review" > "Run workflow",
  with the PR number.
- To keep the API cost within the monthly cap of 3,000 yen, it runs
  automatically only when a non-draft PR is opened, or when a draft becomes
  ready for review and has no Gemini review yet. Pushes, reopens, drafts
  and docs-only changes (`*.md`, `docs/`) do not trigger it. To have a
  revised PR reviewed again, run it manually.
