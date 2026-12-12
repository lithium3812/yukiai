import 'package:latlong2/latlong.dart';

/// A single GPS fix, with the time it was taken.
class PositionFix {
  const PositionFix({
    required this.latitude,
    required this.longitude,
    required this.at,
  });

  final double latitude;
  final double longitude;
  final DateTime at;

  LatLng get latLng => LatLng(latitude, longitude);
}

/// How long a stationary member goes without a send before their
/// position is sent anyway (MVP spec: about every 5 minutes while
/// stationary).
const kStationaryResendInterval = Duration(minutes: 5);

/// Decides whether [current] should be sent to the backend, given the
/// last fix that was successfully sent ([lastSent], null before the
/// first send).
///
/// MVP rule (adaptive updates):
/// - first fix: always send;
/// - moved at least 30 m and at least 45 s since the last send: send;
/// - at least 5 minutes since the last send: send regardless of movement
///   (keeps stationary members' pins from going stale).
bool shouldSendPosition({
  required PositionFix current,
  required PositionFix? lastSent,
  required DateTime now,
}) {
  if (lastSent == null) return true;
  final sinceLastSend = now.difference(lastSent.at);
  if (sinceLastSend >= kStationaryResendInterval) return true;
  if (sinceLastSend < const Duration(seconds: 45)) return false;
  const distance = Distance();
  final moved = distance.as(LengthUnit.Meter, lastSent.latLng, current.latLng);
  return moved >= 30;
}

/// Whether a stationary heartbeat is due: a fix has been sent before and
/// at least [kStationaryResendInterval] has passed since that fix was
/// taken (the same reference point [shouldSendPosition] uses). Before
/// the first send this is false; the position stream drives that one.
bool heartbeatDue({required PositionFix? lastSent, required DateTime now}) {
  if (lastSent == null) return false;
  return now.difference(lastSent.at) >= kStationaryResendInterval;
}

/// Fixes whose reported horizontal accuracy is worse than this are
/// discarded (Gemini review #7): a 500 m cell/Wi-Fi fix would jump a pin
/// across the resort. The last good fix is kept and its pin ages.
const kMaxFixAccuracyMeters = 150.0;

/// Whether a fix with the given horizontal [accuracy] (metres) is good
/// enough to use.
///
/// [hasAccuracy] is false when the platform reported no accuracy
/// (geolocator then supplies 0.0). Such fixes are accepted: rejecting
/// them would stop devices that never report accuracy from sharing at
/// all. A negative value (iOS's marker for an invalid fix) or a
/// non-finite one is rejected, as is anything above
/// [kMaxFixAccuracyMeters].
bool isFixAccurateEnough({
  required double accuracy,
  required bool hasAccuracy,
}) {
  if (!hasAccuracy) return true;
  if (!accuracy.isFinite || accuracy < 0) return false;
  return accuracy <= kMaxFixAccuracyMeters;
}

/// The timestamp to record for a fix: the time the platform reports for
/// it, but never later than [now]. A GPS time slightly ahead of the
/// device clock would otherwise hold back the next send for up to 45 s.
DateTime fixTimestamp(DateTime reported, DateTime now) =>
    reported.isAfter(now) ? now : reported;

/// Whether a fix taken at [at] is newer than the last accepted fix
/// ([lastAt], null before the first). Platforms can replay a cached fix
/// (e.g. `getCurrentPosition` on the heartbeat, or a stream restart);
/// such a fix is not after the last one and must not overwrite it or be
/// sent as current (Gemini review #2).
bool isFixNewer({required DateTime at, required DateTime? lastAt}) =>
    lastAt == null || at.isAfter(lastAt);
