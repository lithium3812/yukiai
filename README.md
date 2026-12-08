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
