import 'dart:math' as math;

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:material_ui/material_ui.dart';
import 'package:yukiai/lift_direction.dart';
import 'package:yukiai/pistes.dart';

const double _lat0 = 36.85;
const double _lng0 = 138.27;
const double _mPerDegLat = 6378137.0 * math.pi / 180;
final double _mPerDegLng = _mPerDegLat * math.cos(_lat0 * math.pi / 180);

/// LatLng at (x east, y north) metres from (_lat0, _lng0).
LatLng _ll(double x, double y) =>
    LatLng(_lat0 + y / _mPerDegLat, _lng0 + x / _mPerDegLng);

const double _eps = 1e-9;

void _expectOffset(Offset actual, Offset expected, {double tol = 1e-9}) {
  expect(actual.dx, closeTo(expected.dx, tol), reason: '$actual vs $expected');
  expect(actual.dy, closeTo(expected.dy, tol), reason: '$actual vs $expected');
}

/// Smallest signed difference between two angles, in radians.
double _angleDiff(double a, double b) {
  var d = (a - b) % (2 * math.pi);
  if (d > math.pi) d -= 2 * math.pi;
  if (d < -math.pi) d += 2 * math.pi;
  return d;
}

/// Distance along [pts] of the point [p], which must lie on the polyline.
double _arcLength(List<Offset> pts, Offset p) {
  var acc = 0.0;
  for (var i = 1; i < pts.length; i++) {
    final a = pts[i - 1];
    final b = pts[i];
    final seg = (b - a).distance;
    final onSeg = ((p - a).distance + (b - p).distance - seg).abs() < 1e-6;
    if (onSeg) return acc + (p - a).distance;
    acc += seg;
  }
  fail('$p is not on the polyline');
}

/// Records drawPath calls; any other canvas call fails the test.
class _PathRecordingCanvas implements Canvas {
  final calls = <(Path, Paint)>[];

  @override
  void drawPath(Path path, Paint paint) => calls.add((path, paint));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('unexpected canvas call: ${invocation.memberName}');
}

void main() {
  group('arrowheadVertices', () {
    for (final (label, deg) in [('0°', 0.0), ('90°', 90.0), ('225°', 225.0)]) {
      test('$label: tip, base midpoint and base width', () {
        const tip = Offset(100, 50);
        final angle = deg * math.pi / 180;
        final v = arrowheadVertices(tip, angle, length: 10, base: 9);
        expect(v, hasLength(3));
        _expectOffset(v[0], tip);

        final baseMid = (v[1] + v[2]) / 2;
        final expectedMid = tip - Offset(math.cos(angle), math.sin(angle)) * 10;
        _expectOffset(baseMid, expectedMid);
        expect((v[1] - v[2]).distance, closeTo(9, _eps));
        // Base is perpendicular to the axis.
        final axis = tip - baseMid;
        final baseVec = v[1] - v[2];
        expect(axis.dx * baseVec.dx + axis.dy * baseVec.dy, closeTo(0, 1e-9));
      });
    }

    test('0° points right: base is to the left of the tip', () {
      final v = arrowheadVertices(Offset.zero, 0, length: 10, base: 9);
      _expectOffset(v[1], const Offset(-10, -4.5));
      _expectOffset(v[2], const Offset(-10, 4.5));
    });

    test('defaults are the style constants', () {
      final v = arrowheadVertices(Offset.zero, 0);
      expect(((v[1] + v[2]) / 2).dx, closeTo(-kLiftArrowLength, _eps));
      expect((v[1] - v[2]).distance, closeTo(kLiftArrowBaseWidth, _eps));
    });
  });

  group('chevronVertices', () {
    test('apex ahead of centre, arms behind and to either side', () {
      const c = Offset(10, 10);
      final v = chevronVertices(c, math.pi / 2, depth: 4, halfWidth: 4.5);
      // Pointing down (south) on screen.
      _expectOffset(v[1], const Offset(10, 12));
      _expectOffset((v[0] + v[2]) / 2, const Offset(10, 8));
      expect((v[0] - v[2]).distance, closeTo(9, _eps));
    });
  });

  group('liftArrowBearing', () {
    test('straight line: equals the segment bearing', () {
      // North-east at 45°, 500 m, several vertices.
      final pts = [for (var i = 0; i <= 5; i++) _ll(i * 70.7, i * 70.7)];
      final angle = liftArrowBearing(pts)!;
      // Up-right on screen: -45°.
      expect(_angleDiff(angle, -math.pi / 4).abs(), lessThan(1e-3));
    });

    test('due north, east, south and west map to screen angles', () {
      expect(
        _angleDiff(
          liftArrowBearing([_ll(0, 0), _ll(0, 300)])!,
          -math.pi / 2,
        ).abs(),
        lessThan(1e-6),
      );
      expect(
        _angleDiff(liftArrowBearing([_ll(0, 0), _ll(300, 0)])!, 0).abs(),
        lessThan(1e-3),
      );
      expect(
        _angleDiff(
          liftArrowBearing([_ll(0, 300), _ll(0, 0)])!,
          math.pi / 2,
        ).abs(),
        lessThan(1e-6),
      );
      expect(
        _angleDiff(liftArrowBearing([_ll(300, 0), _ll(0, 0)])!, math.pi).abs(),
        lessThan(1e-3),
      );
    });

    test('3 m sideways jog at the top: follows the chord, not the jog', () {
      // 500 m due north, then 3 m east.
      final pts = [_ll(0, 0), _ll(0, 500), _ll(3, 500)];
      final angle = liftArrowBearing(pts, backoffMeters: 25)!;
      // Chord: from (0, 478) to (3, 500) → atan(3/22) ≈ 7.8° east of
      // north. The jog alone would be due east (0 rad).
      final expected = math.atan2(-22, 3);
      expect(_angleDiff(angle, expected).abs(), lessThan(1e-3));
      expect(_angleDiff(angle, -math.pi / 2).abs(), lessThan(0.15));
    });

    test('2-point line shorter than the back-off uses the whole line', () {
      final pts = [_ll(0, 0), _ll(10, 10)];
      final angle = liftArrowBearing(pts, backoffMeters: 25)!;
      expect(_angleDiff(angle, -math.pi / 4).abs(), lessThan(1e-3));
    });

    test('degenerate input returns null', () {
      expect(liftArrowBearing([]), isNull);
      expect(liftArrowBearing([_ll(0, 0)]), isNull);
      expect(liftArrowBearing([_ll(5, 5), _ll(5, 5)]), isNull);
    });
  });

  group('chevronPlacements', () {
    test('symmetric about the midpoint, gap of one spacing at it', () {
      const pts = [Offset(0, 0), Offset(500, 0)];
      final placed = chevronPlacements(pts);
      expect(placed, isNotEmpty);
      const mid = 250.0;
      final ds = placed.map((p) => p.distance).toList();
      for (final d in ds) {
        expect((d - mid).abs(), greaterThanOrEqualTo(36 - _eps));
        // Mirror image is present.
        expect(ds.any((o) => (o - (2 * mid - d)).abs() < 1e-9), isTrue);
      }
      // Closest pair straddles the midpoint at ±36.
      expect(
        ds.where((d) => ((d - mid).abs() - 36).abs() < 1e-9),
        hasLength(2),
      );
    });

    test('consecutive spacing is exactly 72 px, including across a vertex', () {
      // L-shape: 150 px right, then 150 px down. Total 300, midpoint at
      // the corner, so positions 114 and 186 straddle the vertex.
      const pts = [Offset(0, 0), Offset(150, 0), Offset(150, 150)];
      final placed = chevronPlacements(pts);
      expect(placed.map((p) => p.distance), [42, 114, 186, 258]);
      for (var i = 1; i < placed.length; i++) {
        final arcA = _arcLength(pts, placed[i - 1].centre);
        final arcB = _arcLength(pts, placed[i].centre);
        expect(arcB - arcA, closeTo(72, 1e-9));
        expect(placed[i].distance - placed[i - 1].distance, closeTo(72, _eps));
      }
      _expectOffset(placed[1].centre, const Offset(114, 0));
      _expectOffset(placed[2].centre, const Offset(150, 36));
    });

    test('none falls inside either end inset', () {
      final pts = [
        const Offset(0, 0),
        const Offset(120, 40),
        const Offset(260, 70),
        const Offset(430, 160),
      ];
      var total = 0.0;
      for (var i = 1; i < pts.length; i++) {
        total += (pts[i] - pts[i - 1]).distance;
      }
      for (final (inset, arrowInset) in [(24.0, 24.0), (60.0, 10.0)]) {
        final placed = chevronPlacements(
          pts,
          inset: inset,
          arrowInset: arrowInset,
        );
        expect(placed, isNotEmpty);
        for (final p in placed) {
          expect(p.distance, greaterThanOrEqualTo(inset));
          expect(p.distance, lessThanOrEqualTo(total - arrowInset));
          expect(
            (p.centre - pts.first).distance,
            greaterThanOrEqualTo(inset - 1e-9),
          );
          expect(
            (p.centre - pts.last).distance,
            greaterThanOrEqualTo(arrowInset - 1e-9),
          );
        }
      }
    });

    test('every angle points from bottom toward top along its segment', () {
      // Zig-zag going up-left on screen.
      const pts = [
        Offset(400, 600),
        Offset(300, 450),
        Offset(320, 300),
        Offset(150, 100),
        Offset(100, 0),
      ];
      final placed = chevronPlacements(pts);
      expect(placed.length, greaterThan(3));
      for (final p in placed) {
        // Find the segment the centre lies on.
        var found = false;
        for (var i = 1; i < pts.length; i++) {
          final a = pts[i - 1];
          final b = pts[i];
          final onSeg =
              ((p.centre - a).distance +
                      (b - p.centre).distance -
                      (b - a).distance)
                  .abs() <
              1e-6;
          if (!onSeg) continue;
          found = true;
          final seg = b - a;
          final dir = Offset(math.cos(p.angle), math.sin(p.angle));
          expect(dir.dx * seg.dx + dir.dy * seg.dy, greaterThan(0));
        }
        expect(found, isTrue);
      }
      // Bottom → top order.
      for (var i = 1; i < placed.length; i++) {
        expect(placed[i].distance, greaterThan(placed[i - 1].distance));
      }
    });

    test('100 px line gives 0 chevrons; 246 px line gives 2', () {
      expect(chevronPlacements(const [Offset(0, 0), Offset(100, 0)]), isEmpty);
      // Super Quad at z15, drawn diagonally.
      final d = 246 / math.sqrt2;
      final placed = chevronPlacements([
        const Offset(10, 10),
        Offset(10 + d, 10 + d),
      ]);
      expect(placed, hasLength(2));
      expect(placed[0].distance, closeTo(87, 1e-9));
      expect(placed[1].distance, closeTo(159, 1e-9));
    });

    test('viewport culling drops off-screen centres, keeps the margin', () {
      const pts = [Offset(0, 100), Offset(1000, 100)];
      final all = chevronPlacements(pts);
      // Midpoint 500 → 32, 104, 176, ..., 968.
      expect(all.map((p) => p.distance).first, closeTo(32, _eps));
      const viewport = Rect.fromLTWH(200, 0, 400, 200);
      final culled = chevronPlacements(pts, viewport: viewport);
      expect(culled.length, lessThan(all.length));
      final inflated = viewport.inflate(kLiftChevronCullMargin);
      for (final p in culled) {
        expect(inflated.contains(p.centre), isTrue);
      }
      // Every unculled chevron that is inside the inflated viewport is kept.
      final expected = all
          .where((p) => inflated.contains(p.centre))
          .map((p) => p.distance);
      expect(culled.map((p) => p.distance), expected.toList());
      // 608 is outside the viewport (x ≤ 600) but inside the 16 px
      // margin, so it is kept; 176 is beyond the margin (x ≥ 184).
      expect(culled.map((p) => p.distance), [248, 320, 392, 464, 536, 608]);
    });

    test('degenerate input gives no chevrons', () {
      expect(chevronPlacements(const []), isEmpty);
      expect(chevronPlacements(const [Offset(1, 1)]), isEmpty);
      expect(chevronPlacements(const [Offset(1, 1), Offset(1, 1)]), isEmpty);
    });

    test('zero-length segments are skipped', () {
      const pts = [
        Offset(0, 0),
        Offset(150, 0),
        Offset(150, 0),
        Offset(150, 150),
      ];
      final placed = chevronPlacements(pts);
      expect(placed.map((p) => p.distance), [42, 114, 186, 258]);
      for (final p in placed) {
        expect(p.angle.isFinite, isTrue);
      }
    });
  });

  group('liftChevronsVisible', () {
    test('gate at zoom 15', () {
      expect(kLiftChevronMinZoom, 15);
      expect(liftChevronsVisible(14.9), isFalse);
      expect(liftChevronsVisible(15), isTrue);
      expect(liftChevronsVisible(17), isTrue);
    });
  });

  group('style guards', () {
    test('arrowhead and chevron colours match the lift line', () {
      expect(kLiftArrowColor, LiftLine.coreColor);
      expect(kLiftArrowCasingColor, LiftLine.casingColor);
      expect(kLiftChevronColor, LiftLine.coreColor);
      expect(kLiftChevronCasingColor, LiftLine.casingColor);
    });

    test('casings are visible and wider than the strokes', () {
      expect(kLiftArrowCasingWidth, greaterThan(0));
      expect(kLiftChevronCasingWidth, greaterThan(kLiftChevronStrokeWidth));
    });

    test('plan values', () {
      expect(kLiftArrowLength, 10);
      expect(kLiftArrowBaseWidth, 9);
      expect(kLiftArrowBackoffMeters, 25);
      expect(kLiftChevronSpacing, 72);
      expect(kLiftChevronBottomInset, 24);
      expect(kLiftChevronTopInset, 24);
    });
  });

  group('arrowheadPath', () {
    test('is the closed triangle from arrowheadVertices', () {
      const tip = Offset(50, 50);
      final path = arrowheadPath(tip, -math.pi / 2); // pointing up
      final bounds = path.getBounds();
      expect(bounds.top, closeTo(tip.dy, 1e-6));
      expect(bounds.bottom, closeTo(tip.dy + kLiftArrowLength, 1e-6));
      expect(bounds.width, closeTo(kLiftArrowBaseWidth, 1e-6));
      expect(
        path.contains(tip + const Offset(0, kLiftArrowLength / 2)),
        isTrue,
      );
      expect(path.contains(tip - const Offset(0, 1)), isFalse);
    });
  });

  group('liftArrowheads', () {
    test('tip on the top station, angle from liftArrowBearing', () {
      final lift = LiftLine(name: 'a', points: [_ll(0, 0), _ll(300, 300)]);
      final arrows = liftArrowheads([lift]);
      expect(arrows, hasLength(1));
      expect(arrows.single.tip, lift.top);
      expect(arrows.single.angle, liftArrowBearing(lift.points));
      expect(_angleDiff(arrows.single.angle, -math.pi / 4), closeTo(0, 1e-4));
    });

    test('skips lifts without a defined bearing', () {
      final p = _ll(0, 0);
      final arrows = liftArrowheads([
        LiftLine(name: 'zero', points: [p, p]),
        LiftLine(name: 'ok', points: [_ll(0, 0), _ll(0, 100)]),
      ]);
      expect(arrows, hasLength(1));
      expect(arrows.single.tip, _ll(0, 100));
    });
  });

  group('LiftArrowheadPainter', () {
    test('never hits and repaints only when geometry changes', () {
      final painter = LiftArrowheadPainter(
        tips: const [Offset(10, 10)],
        angles: const [0],
      );
      expect(painter.hitTest(const Offset(10, 10)), isFalse);
      expect(painter.hitTest(const Offset(5, 10)), isFalse);
      expect(
        painter.shouldRepaint(
          LiftArrowheadPainter(tips: const [Offset(10, 10)], angles: const [0]),
        ),
        isFalse,
      );
      expect(
        painter.shouldRepaint(
          LiftArrowheadPainter(tips: const [Offset(11, 10)], angles: const [0]),
        ),
        isTrue,
      );
    });
  });

  group('LiftDirectionLayer.arrowheads', () {
    // A lift running north whose top station is the map centre.
    final lift = LiftLine(name: 'a', points: [_ll(0, -400), _ll(0, 0)]);

    Widget map({void Function(TapPosition, LatLng)? onLongPress}) =>
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 400,
              height: 400,
              child: FlutterMap(
                options: MapOptions(
                  initialCenter: lift.top,
                  initialZoom: 15,
                  onLongPress: onLongPress,
                ),
                children: [
                  LiftDirectionLayer.arrowheads(lifts: [lift]),
                ],
              ),
            ),
          ),
        );

    LiftArrowheadPainter painterOf(WidgetTester tester) => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((c) => c.painter)
        .whereType<LiftArrowheadPainter>()
        .single;

    testWidgets('puts the tip on the projected top station, pointing up', (
      tester,
    ) async {
      await tester.pumpWidget(map());
      final painter = painterOf(tester);
      expect(painter.tips, hasLength(1));
      _expectOffset(painter.tips.single, const Offset(200, 200), tol: 1e-6);
      expect(_angleDiff(painter.angles.single, -math.pi / 2), closeTo(0, 1e-6));
    });

    testWidgets('ignores pointers: long-press on the arrowhead still '
        'reaches the map', (tester) async {
      LatLng? pressed;
      await tester.pumpWidget(map(onLongPress: (_, p) => pressed = p));
      expect(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is LiftArrowheadPainter,
          ),
          matching: find.byType(IgnorePointer),
        ),
        findsWidgets,
      );
      // Inside the arrowhead: 5 px below the tip (map centre).
      final centre = tester.getCenter(find.byType(FlutterMap));
      await tester.longPressAt(centre + const Offset(0, 5));
      await tester.pumpAndSettle();
      expect(pressed, isNotNull);
    });
  });

  group('chevronPath', () {
    test('is the open chevron from chevronVertices', () {
      const centre = Offset(50, 50);
      final v = chevronVertices(centre, -math.pi / 2);
      final metrics = chevronPath(
        centre,
        -math.pi / 2,
      ).computeMetrics().toList();
      // One open contour of two arms.
      expect(metrics, hasLength(1));
      final m = metrics.single;
      expect(m.isClosed, isFalse);
      expect(
        m.length,
        closeTo((v[1] - v[0]).distance + (v[2] - v[1]).distance, 1e-6),
      );
      _expectOffset(m.getTangentForOffset(0)!.position, v[0], tol: 1e-6);
      _expectOffset(m.getTangentForOffset(m.length)!.position, v[2], tol: 1e-6);
    });
  });

  group('LiftChevronPainter', () {
    test('paints one white casing pass, then one dark pass on top', () {
      final painter = LiftChevronPainter(
        centres: const [Offset(20, 20), Offset(20, 92)],
        angles: const [-math.pi / 2, -math.pi / 2],
      );
      final canvas = _PathRecordingCanvas();
      painter.paint(canvas, const Size(100, 100));
      expect(canvas.calls, hasLength(2));
      final (casingPath, casing) = canvas.calls[0];
      final (darkPath, dark) = canvas.calls[1];
      expect(casing.style, PaintingStyle.stroke);
      expect(casing.color.toARGB32(), kLiftChevronCasingColor.toARGB32());
      expect(casing.strokeWidth, closeTo(kLiftChevronCasingWidth, 1e-6));
      expect(dark.style, PaintingStyle.stroke);
      expect(dark.color.toARGB32(), kLiftChevronColor.toARGB32());
      expect(dark.strokeWidth, closeTo(kLiftChevronStrokeWidth, 1e-6));
      for (final p in [casing, dark]) {
        expect(p.strokeCap, StrokeCap.round);
        expect(p.strokeJoin, StrokeJoin.round);
      }
      // Both passes stroke the same path: one open chevron per centre.
      expect(identical(casingPath, darkPath), isTrue);
      final contours = casingPath.computeMetrics().toList();
      expect(contours, hasLength(2));
      expect(contours.every((m) => !m.isClosed), isTrue);
      final bounds = casingPath.getBounds();
      expect(bounds.center.dx, closeTo(20, 1e-6));
      expect(bounds.top, closeTo(20 - kLiftChevronDepth / 2, 1e-4));
      expect(bounds.bottom, closeTo(92 + kLiftChevronDepth / 2, 1e-4));
    });

    test('paints nothing without chevrons', () {
      final painter = LiftChevronPainter(centres: const [], angles: const []);
      expect(
        (Canvas c) => painter.paint(c, const Size(100, 100)),
        paintsNothing,
      );
    });

    test('never hits and repaints only when geometry changes', () {
      final painter = LiftChevronPainter(
        centres: const [Offset(10, 10)],
        angles: const [0],
      );
      expect(painter.hitTest(const Offset(10, 10)), isFalse);
      expect(painter.hitTest(const Offset(11, 10)), isFalse);
      expect(
        painter.shouldRepaint(
          LiftChevronPainter(
            centres: const [Offset(10, 10)],
            angles: const [0],
          ),
        ),
        isFalse,
      );
      expect(
        painter.shouldRepaint(
          LiftChevronPainter(
            centres: const [Offset(10, 11)],
            angles: const [0],
          ),
        ),
        isTrue,
      );
      expect(
        painter.shouldRepaint(
          LiftChevronPainter(
            centres: const [Offset(10, 10)],
            angles: const [1],
          ),
        ),
        isTrue,
      );
    });
  });

  group('LiftDirectionLayer.chevrons', () {
    // A 1600 m lift running north whose midpoint is the map centre. At
    // z15 (~3.8 m/px here) it is ~419 px long, so both ends are off the
    // 400 px map: the case chevrons exist for.
    final lift = LiftLine(name: 'a', points: [_ll(0, -800), _ll(0, 800)]);
    final centre = _ll(0, 0);

    Widget map(
      MapController controller, {
      double zoom = 14,
      void Function(TapPosition, LatLng)? onLongPress,
    }) => Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: 400,
          height: 400,
          child: FlutterMap(
            mapController: controller,
            options: MapOptions(
              initialCenter: centre,
              initialZoom: zoom,
              onLongPress: onLongPress,
            ),
            children: [
              LiftDirectionLayer.chevrons(lifts: [lift]),
            ],
          ),
        ),
      ),
    );

    Iterable<LiftChevronPainter> painters(WidgetTester tester) => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((c) => c.painter)
        .whereType<LiftChevronPainter>();

    testWidgets('zoom gate: nothing at z14, uphill chevrons from z15', (
      tester,
    ) async {
      final controller = MapController();
      await tester.pumpWidget(map(controller));
      expect(painters(tester), isEmpty);

      controller.move(centre, 14.99);
      await tester.pump();
      expect(painters(tester), isEmpty);

      for (final zoom in [15.0, 16.0, 17.0]) {
        controller.move(centre, zoom);
        await tester.pump();
        final painter = painters(tester).single;
        expect(painter.centres, isNotEmpty, reason: 'z$zoom');
        for (var i = 0; i < painter.centres.length; i++) {
          // On the line, pointing up (north = uphill for this lift).
          expect(painter.centres[i].dx, closeTo(200, 1e-6), reason: 'z$zoom');
          expect(
            _angleDiff(painter.angles[i], -math.pi / 2),
            closeTo(0, 1e-6),
            reason: 'z$zoom',
          );
          // Culled to the viewport (plus margin).
          expect(
            painter.centres[i].dy,
            inInclusiveRange(
              -kLiftChevronCullMargin,
              400 + kLiftChevronCullMargin,
            ),
          );
        }
        // Symmetric about the midpoint (map centre), one spacing apart,
        // with a one-spacing gap at the midpoint.
        final ys = [for (final c in painter.centres) c.dy]..sort();
        for (var i = 1; i < ys.length; i++) {
          final gap = ys[i] - ys[i - 1];
          expect(gap, closeTo(kLiftChevronSpacing, 0.5), reason: 'z$zoom');
        }
        for (var i = 0; i < ys.length; i++) {
          expect(
            ys[i] - 200,
            closeTo(200 - ys[ys.length - 1 - i], 0.5),
            reason: 'z$zoom',
          );
        }
        expect(
          ys.every((y) => (y - 200).abs() >= kLiftChevronSpacing / 2 - 0.5),
          isTrue,
        );
      }

      // z15: ~419 px line → midpoint ± 36, 108, 180 px.
      controller.move(centre, 15);
      await tester.pump();
      expect(painters(tester).single.centres, hasLength(6));

      // And back below the gate.
      controller.move(centre, 14.5);
      await tester.pump();
      expect(painters(tester), isEmpty);
    });

    testWidgets('ignores pointers: long-press on a chevron still reaches '
        'the map', (tester) async {
      LatLng? pressed;
      final controller = MapController();
      await tester.pumpWidget(
        map(controller, zoom: 15, onLongPress: (_, p) => pressed = p),
      );
      final painter = painters(tester).single;
      expect(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is LiftChevronPainter,
          ),
          matching: find.byType(IgnorePointer),
        ),
        findsWidgets,
      );
      // No rotation, so layer pixels are map pixels.
      final topLeft = tester.getTopLeft(find.byType(FlutterMap));
      await tester.longPressAt(topLeft + painter.centres.first);
      await tester.pumpAndSettle();
      expect(pressed, isNotNull);
    });
  });
}
