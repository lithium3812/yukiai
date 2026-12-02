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
  if (sinceLastSend >= const Duration(minutes: 5)) return true;
  if (sinceLastSend < const Duration(seconds: 45)) return false;
  const distance = Distance();
  final moved = distance.as(LengthUnit.Meter, lastSent.latLng, current.latLng);
  return moved >= 30;
}
