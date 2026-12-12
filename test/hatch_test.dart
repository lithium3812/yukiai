import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:yukiai/hatch.dart';
import 'package:yukiai/pistes.dart';
import 'package:yukiai/resorts.dart';

const double _lat0 = 36.85;
const double _lng0 = 138.30;
const double _mPerDegLat = 6378137.0 * math.pi / 180;
final double _mPerDegLng = _mPerDegLat * math.cos(_lat0 * math.pi / 180);

/// Local metres (x east, y north) around (_lat0, _lng0). Same projection
/// family as lib/hatch.dart; the origin differs, which only shifts.
(double, double) _xy(LatLng p) =>
    ((p.longitude - _lng0) * _mPerDegLng, (p.latitude - _lat0) * _mPerDegLat);

LatLng _ll(double x, double y) =>
    LatLng(_lat0 + y / _mPerDegLat, _lng0 + x / _mPerDegLng);

ResortOverlay _overlayOf(String difficulty, List<List<LatLng>> outers) =>
    ResortOverlay(
      areas: [
        PisteArea(
          difficulty: difficulty,
          outers: outers,
          holes: [for (final _ in outers) const []],
        ),
      ],
      lifts: const [],
    );

void main() {
  group('advancedHatchLines on a synthetic 300 m square', () {
    // Centred on the test origin, so lib/hatch.dart picks the same
    // projection centre and coordinates compare exactly.
    const h = 150.0;
    final square = [_ll(-h, -h), _ll(h, -h), _ll(h, h), _ll(-h, h)];
    final lines = advancedHatchLines(_overlayOf('advanced', [square]));

    test('produces two-point segments', () {
      // Diagonal 424 m / 30 m spacing -> about 14 lines.
      expect(lines.length, inInclusiveRange(12, 16));
      for (final line in lines) {
        expect(line, hasLength(2));
      }
    });

    test('segments run at 45 degrees', () {
      for (final line in lines) {
        final (x1, y1) = _xy(line[0]);
        final (x2, y2) = _xy(line[1]);
        final angle =
            math.atan2((y2 - y1).abs(), (x2 - x1).abs()) * 180 / math.pi;
        expect(angle, closeTo(kHatchAngleDegrees, 0.01));
        // Both components have the same sign: south-west to north-east.
        expect((x2 - x1) * (y2 - y1), greaterThan(0));
      }
    });

    test('segments are spaced by kHatchSpacingMeters', () {
      // Perpendicular offset of the line x - y = c is c / sqrt(2).
      final offsets = [
        for (final line in lines)
          () {
            final (x, y) = _xy(line[0]);
            return (x - y) / math.sqrt2;
          }(),
      ]..sort();
      for (var i = 1; i < offsets.length; i++) {
        expect(offsets[i] - offsets[i - 1], closeTo(kHatchSpacingMeters, 0.01));
      }
    });

    test('every endpoint lies inside or on the square', () {
      const tolerance = 1e-3; // metres
      for (final line in lines) {
        for (final p in line) {
          final (x, y) = _xy(p);
          expect(x, inInclusiveRange(-h - tolerance, h + tolerance));
          expect(y, inInclusiveRange(-h - tolerance, h + tolerance));
        }
      }
    });

    test('holes are excluded', () {
      final hole = [_ll(-50, -50), _ll(-50, 50), _ll(50, 50), _ll(50, -50)];
      final withHole = advancedHatchLines(
        ResortOverlay(
          areas: [
            PisteArea(
              difficulty: 'advanced',
              outers: [square],
              holes: [
                [hole],
              ],
            ),
          ],
          lifts: const [],
        ),
      );
      expect(withHole.length, greaterThan(lines.length));
      for (final line in withHole) {
        final (x1, y1) = _xy(line[0]);
        final (x2, y2) = _xy(line[1]);
        final (mx, my) = ((x1 + x2) / 2, (y1 + y2) / 2);
        final insideHole = mx.abs() < 49.99 && my.abs() < 49.99;
        expect(insideHole, isFalse);
      }
    });
  });

  test('only advanced areas are hatched', () {
    final square = [_ll(0, 0), _ll(300, 0), _ll(300, 300), _ll(0, 300)];
    for (final d in ['easy', 'intermediate', 'expert', 'freeride']) {
      expect(advancedHatchLines(_overlayOf(d, [square])), isEmpty, reason: d);
    }
    expect(advancedHatchLines(ResortOverlay.empty), isEmpty);
  });

  group('bundled Madarao asset', () {
    late ResortOverlay overlay;
    late List<List<LatLng>> lines;

    setUpAll(() {
      final raw = jsonDecode(
        File(kMadarao.pistesAsset!).readAsStringSync(),
      ) as Map<String, dynamic>;
      overlay = parseResortOverlay(raw);
      lines = advancedHatchLines(overlay);
    });

    test('advanced hatch has segments inside the advanced bboxes', () {
      expect(lines, isNotEmpty);
      final boxes = [
        for (final area in overlay.areas)
          if (area.difficulty == 'advanced')
            for (final ring in area.outers)
              (
                ring.map((p) => p.latitude).reduce(math.min),
                ring.map((p) => p.latitude).reduce(math.max),
                ring.map((p) => p.longitude).reduce(math.min),
                ring.map((p) => p.longitude).reduce(math.max),
              ),
      ];
      expect(boxes, isNotEmpty);
      const eps = 1e-9; // degrees, for projection round-trip error
      for (final line in lines) {
        for (final p in line) {
          final inSome = boxes.any(
            (b) =>
                p.latitude >= b.$1 - eps &&
                p.latitude <= b.$2 + eps &&
                p.longitude >= b.$3 - eps &&
                p.longitude <= b.$4 + eps,
          );
          expect(inSome, isTrue, reason: '$p');
        }
      }
    });
  });
}
