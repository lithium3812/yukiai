import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// ADR-005: repeat usage is measured with a device-based anonymous ID.
///
/// The ID is a random UUID v4 generated once on the device and persisted
/// in shared preferences. It is NOT an advertising ID (no IDFA / AAID),
/// is never linked to a name, email or account, and is only sent to the
/// backend when creating or joining a group so repeat visits can be
/// counted in aggregate.
class DeviceIdStore {
  DeviceIdStore({String Function()? generate})
    : _generate = generate ?? generateUuidV4;

  static const _deviceIdKey = 'device_id';

  final String Function() _generate;

  /// The persisted device ID, generating and storing one on first use.
  /// A stored value that is not a valid UUID v4 (corrupted or written
  /// by something else) is replaced with a fresh one.
  Future<String> getOrCreate() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceIdKey);
    if (existing != null && isUuidV4(existing)) return existing;
    final id = _generate();
    await prefs.setString(_deviceIdKey, id);
    return id;
  }
}

final RegExp _uuidV4Pattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

/// Whether [value] is a lowercase hyphenated UUID v4 string.
bool isUuidV4(String value) => _uuidV4Pattern.hasMatch(value);

/// Generates a random UUID v4 (lowercase, hyphenated). Uses a secure
/// random source unless one is injected (tests).
String generateUuidV4([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10xx
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
      '${hex.substring(20)}';
}
