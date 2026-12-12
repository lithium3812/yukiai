import 'dart:ui' show AppLifecycleState;

/// Whether the periodic `get_state` poll should run in app lifecycle
/// [state] (Gemini review #1: no background fetching of friends'
/// positions).
///
/// Polls while the app is visible: `resumed`, and `inactive`, which on
/// Android also covers the visible-but-unfocused window in split screen.
/// Stops while `hidden`, `paused` or `detached` (screen off, phone in a
/// pocket). Null (lifecycle not reported yet) counts as visible.
///
/// Only friends' positions are gated; sending our own position and the
/// stationary heartbeat keep running in the background.
bool shouldPollState(AppLifecycleState? state) => switch (state) {
  null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
  AppLifecycleState.hidden ||
  AppLifecycleState.paused ||
  AppLifecycleState.detached => false,
};
