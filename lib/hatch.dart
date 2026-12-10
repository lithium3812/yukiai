import 'dart:math' as math;

import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'pistes.dart';

// Diagonal hatch for advanced pistes (decided 2026-12-10). The advanced
// fill is translucent black, which blends into the hillshade; the hatch
// is a second visual channel that survives the terrain shading.

/// Perpendicular distance between neighbouring hatch lines, in metres.
const double kHatchSpacingMeters = 30;

/// Hatch line direction in degrees, counter-clockwise from east in the
/// local metre projection (45 = running south-west to north-east).
/// Web Mercator is conformal, so the angle is preserved on screen.
const double kHatchAngleDegrees = 45;

/// Hatch line colour (#212121) and alpha.
const Color kHatchBaseColor = Color(0xFF212121);
const double kHatchAlpha = 0.35;

/// Hatch line width in logical pixels.
const double kHatchStrokeWidth = 0.8;

/// Hatch line colour as drawn on the map and in the legend.
final Color kHatchColor = kHatchBaseColor.withValues(alpha: kHatchAlpha);

/// Legend swatch hatch spacing in logical pixels (the swatch is 14x10,
/// so metre spacing cannot be reproduced; this keeps 2-3 visible lines).
const double kLegendHatchSpacingPx = 4;

const double _earthRadius = 6378137.0;
const double _degToRad = math.pi / 180;

/// Hatch line segments for every piste area whose style is hatched
/// ([DifficultyStyle.hatched]; today only advanced), clipped to the
/// area's polygons (holes excluded). Each result is a two-point
/// polyline. Pure and deterministic: compute once per overlay load.
///
/// Lines are anchored to one grid around the overlay's hatched areas, so
/// separate polygon parts share a continuous pattern.
List<List<LatLng>> advancedHatchLines(
  ResortOverlay overlay, {
  double spacingMeters = kHatchSpacingMeters,
  double angleDegrees = kHatchAngleDegrees,
}) {
  final areas = [
    for (final area in overlay.areas)
      if (difficultyStyleFor(area.difficulty)?.hatched ?? false) area,
  ];
  if (areas.isEmpty || spacingMeters <= 0) return const [];

  // Local equirectangular projection around the hatched areas' bbox centre.
  var minLat = double.infinity, maxLat = -double.infinity;
  var minLng = double.infinity, maxLng = -double.infinity;
  for (final area in areas) {
    for (final ring in area.outers) {
      for (final p in ring) {
        minLat = math.min(minLat, p.latitude);
        maxLat = math.max(maxLat, p.latitude);
        minLng = math.min(minLng, p.longitude);
        maxLng = math.max(maxLng, p.longitude);
      }
    }
  }
  final projection = _LocalProjection(
    lat0: (minLat + maxLat) / 2,
    lng0: (minLng + maxLng) / 2,
    angleRad: angleDegrees * _degToRad,
  );

  final lines = <List<LatLng>>[];
  for (final area in areas) {
    for (var i = 0; i < area.outers.length; i++) {
      final rings = [
        projection.toUv(area.outers[i]),
        for (final hole in area.holes[i]) projection.toUv(hole),
      ];
      for (final (u, v0, v1) in _scanSegments(rings, spacingMeters)) {
        lines.add([projection.toLatLng(u, v0), projection.toLatLng(u, v1)]);
      }
    }
  }
  return lines;
}

/// Scanline fill in (u, v) space: for every grid line u = k * spacing,
/// the inside intervals [v0, v1] of [rings] under the even-odd rule.
Iterable<(double, double, double)> _scanSegments(
  List<List<(double, double)>> rings,
  double spacing,
) sync* {
  var minU = double.infinity, maxU = -double.infinity;
  for (final (u, _) in rings.first) {
    minU = math.min(minU, u);
    maxU = math.max(maxU, u);
  }
  final kStart = (minU / spacing).ceil();
  final kEnd = (maxU / spacing).floor();
  for (var k = kStart; k <= kEnd; k++) {
    final u = k * spacing;
    final crossings = <double>[];
    for (final ring in rings) {
      for (var j = 0; j < ring.length; j++) {
        final (u1, v1) = ring[j];
        final (u2, v2) = ring[(j + 1) % ring.length];
        // Half-open rule so a vertex on the scanline counts once.
        if ((u1 <= u && u < u2) || (u2 <= u && u < u1)) {
          crossings.add(v1 + (u - u1) / (u2 - u1) * (v2 - v1));
        }
      }
    }
    crossings.sort();
    for (var j = 0; j + 1 < crossings.length; j += 2) {
      if (crossings[j + 1] > crossings[j]) {
        yield (u, crossings[j], crossings[j + 1]);
      }
    }
  }
}

/// Equirectangular metres around (lat0, lng0), rotated so v runs along
/// the hatch direction and u is perpendicular to it.
class _LocalProjection {
  _LocalProjection({
    required this.lat0,
    required this.lng0,
    required double angleRad,
  }) : _cos = math.cos(angleRad),
       _sin = math.sin(angleRad),
       _mPerDegLat = _earthRadius * _degToRad,
       _mPerDegLng = _earthRadius * _degToRad * math.cos(lat0 * _degToRad);

  final double lat0;
  final double lng0;
  final double _cos;
  final double _sin;
  final double _mPerDegLat;
  final double _mPerDegLng;

  List<(double, double)> toUv(List<LatLng> ring) => [
    for (final p in ring) _toUv(p),
  ];

  (double, double) _toUv(LatLng p) {
    final x = (p.longitude - lng0) * _mPerDegLng;
    final y = (p.latitude - lat0) * _mPerDegLat;
    // u = p . normal(-sin, cos); v = p . direction(cos, sin)
    return (-x * _sin + y * _cos, x * _cos + y * _sin);
  }

  LatLng toLatLng(double u, double v) {
    final x = -u * _sin + v * _cos;
    final y = u * _cos + v * _sin;
    return LatLng(lat0 + y / _mPerDegLat, lng0 + x / _mPerDegLng);
  }
}
