import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Persists the current group session (and a few one-time flags) in
/// shared preferences so re-opening the app rejoins the same group.
class SessionStore {
  static const _sessionKey = 'session';
  static const _nameKey = 'last_name';
  static const _alwaysPromptShownKey = 'always_prompt_shown';
  static const _lastResortIdKey = 'last_resort_id';

  Future<Session?> loadSession() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_sessionKey);
    if (raw == null) return null;
    try {
      return Session.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSession(Session session) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sessionKey, jsonEncode(session.toJson()));
    await prefs.setString(_nameKey, session.name);
  }

  Future<void> clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_sessionKey);
  }

  /// The name used last time, to pre-fill the home screen form.
  Future<String?> loadLastName() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_nameKey);
  }

  /// The resort of the last group created or joined, to pre-fill the
  /// create-flow picker (multi-resort plan §2.3). May be an id this
  /// build does not know; callers check it against their registry.
  Future<String?> loadLastResortId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_lastResortIdKey);
  }

  Future<void> saveLastResortId(String resortId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastResortIdKey, resortId);
  }

  /// Whether the "always location" upgrade rationale has already been
  /// shown once (it must never nag).
  Future<bool> alwaysPromptShown() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_alwaysPromptShownKey) ?? false;
  }

  Future<void> markAlwaysPromptShown() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_alwaysPromptShownKey, true);
  }
}
