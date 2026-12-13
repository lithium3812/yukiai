import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yukiai/course_labels.dart';
import 'package:yukiai/lift_labels.dart';
import 'package:yukiai/pistes.dart';

const LatLng _centre = LatLng(36.85, 138.27);

/// A point [dx] / [dy] metres east / north of [_centre].
LatLng _at(double dx, double dy) => LatLng(
  _centre.latitude + dy / 111320,
  _centre.longitude + dx / (111320 * 0.8004), // cos(36.85°)
);

CourseLabel _course(
  String name,
  double length, {
  LatLng point = _centre,
  String? difficulty = 'easy',
}) => CourseLabel(
  name: name,
  point: point,
  length: length,
  difficulty: difficulty,
);

/// A north-running lift whose label midpoint is [mid].
LiftLine _lift(String name, LatLng mid) => LiftLine(
  name: name,
  points: [
    LatLng(mid.latitude - 0.002, mid.longitude),
    LatLng(mid.latitude + 0.002, mid.longitude),
  ],
);

Widget _map({
  required double zoom,
  required List<CourseLabel> courses,
  List<LiftLine> lifts = const [],
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: Center(
    child: SizedBox(
      width: 400,
      height: 400,
      child: FlutterMap(
        // initialZoom is read once: a new zoom needs a new map state.
        key: ValueKey(zoom),
        options: MapOptions(initialCenter: _centre, initialZoom: zoom),
        children: [
          CourseLabelLayer(courses: courses, lifts: lifts),
          LiftLabelLayer(lifts: lifts),
        ],
      ),
    ),
  ),
);

void main() {
  test('course labels are zoom-gated at 15, stricter than lifts', () {
    expect(courseLabelsVisible(14.99), isFalse);
    expect(courseLabelsVisible(15), isTrue);
    expect(kCourseLabelMinZoom, greaterThan(kLiftLabelMinZoom));
  });

  group('selectLiftLabels with blocked rects (lift labels win)', () {
    const screen = Rect.fromLTWH(0, 0, 400, 800);
    LiftLabelCandidate c(String label, double length, Rect rect) =>
        LiftLabelCandidate(label: label, length: length, rect: rect);

    test('a candidate overlapping a blocked rect is dropped, however long', () {
      const lift = Rect.fromLTWH(100, 100, 60, 16);
      final accepted = selectLiftLabels(
        [
          c('Long course', 5000, const Rect.fromLTWH(140, 104, 80, 16)),
          c('Clear course', 10, const Rect.fromLTWH(100, 200, 80, 16)),
        ],
        screen,
        blocked: const [lift],
      );
      expect(accepted.map((a) => a.label), ['Clear course']);
    });

    test('a blocked course does not block a shorter one behind it', () {
      // "Long" loses to the lift; "Short" overlaps only "Long", so it
      // is kept.
      final accepted = selectLiftLabels(
        [
          c('Long', 900, const Rect.fromLTWH(150, 100, 60, 16)),
          c('Short', 300, const Rect.fromLTWH(200, 100, 60, 16)),
        ],
        screen,
        blocked: const [Rect.fromLTWH(100, 100, 60, 16)],
      );
      expect(accepted.map((a) => a.label), ['Short']);
    });

    test('no blocked rects behaves as before', () {
      final a = c('A', 900, const Rect.fromLTWH(100, 100, 60, 16));
      final b = c('B', 300, const Rect.fromLTWH(110, 100, 60, 16));
      expect(selectLiftLabels([b, a], screen).map((x) => x.label), ['A']);
    });
  });

  test('label colours: dark shade per difficulty, grey when untagged', () {
    expect(courseLabelColor('easy'), const Color(0xFF2E7D32));
    expect(courseLabelColor('intermediate'), const Color(0xFFC62828));
    expect(courseLabelColor('advanced'), const Color(0xFF212121));
    expect(courseLabelColor('expert'), courseLabelColor('freeride'));
    expect(courseLabelColor(null), const Color(0xFF616161));
    expect(courseLabelColor('novice'), const Color(0xFF616161));
  });

  group('CourseLabelLayer', () {
    testWidgets('hidden below z15, shown from z15', (tester) async {
      final courses = [_course('Sky View', 1378)];
      await tester.pumpWidget(_map(zoom: 14.5, courses: courses));
      expect(find.text('Sky View'), findsNothing);
      await tester.pumpWidget(_map(zoom: 15, courses: courses));
      await tester.pump();
      // Halo + fill.
      expect(find.text('Sky View'), findsNWidgets(2));
    });

    testWidgets('drawn in the difficulty colour, 10 px w500', (tester) async {
      await tester.pumpWidget(
        _map(
          zoom: 15,
          courses: [_course('Giant', 600, difficulty: 'intermediate')],
        ),
      );
      await tester.pump();
      final fill = tester.widgetList<Text>(find.text('Giant')).last.style!;
      expect(fill.color, const Color(0xFFC62828));
      expect(fill.fontSize, kCourseLabelFontSize);
      expect(fill.fontWeight, FontWeight.w500);
    });

    testWidgets('same-named courses keep their own difficulty colours', (
      tester,
    ) async {
      await tester.pumpWidget(
        _map(
          zoom: 15,
          courses: [
            _course('Family', 800, difficulty: 'easy', point: _at(0, 150)),
            _course(
              'Family',
              600,
              difficulty: 'advanced',
              point: _at(0, -150),
            ),
          ],
        ),
      );
      await tester.pump();
      final texts = tester.widgetList<Text>(find.text('Family')).toList();
      // Halo + fill per label; fills carry the non-null difficulty colours.
      expect(texts, hasLength(4));
      final fills = {
        for (final t in texts)
          if (t.style?.foreground == null) t.style!.color,
      };
      expect(fills, {const Color(0xFF2E7D32), const Color(0xFF212121)});
    });

    testWidgets('a lift label wins over a longer course at the same spot', (
      tester,
    ) async {
      await tester.pumpWidget(
        _map(
          zoom: 15,
          courses: [_course('Very long course', 5000)],
          lifts: [_lift('No.1', _centre)],
        ),
      );
      await tester.pump();
      expect(find.text('No.1'), findsNWidgets(2));
      expect(find.text('Very long course'), findsNothing);
    });

    testWidgets('a course clear of the lift label is kept', (tester) async {
      await tester.pumpWidget(
        _map(
          zoom: 15,
          courses: [_course('Clear', 300, point: _at(0, -150))],
          lifts: [_lift('No.1', _centre)],
        ),
      );
      await tester.pump();
      expect(find.text('No.1'), findsNWidgets(2));
      expect(find.text('Clear'), findsNWidgets(2));
    });

    testWidgets('the longer of two colliding courses wins', (tester) async {
      await tester.pumpWidget(
        _map(
          zoom: 15,
          courses: [
            _course('Short run', 300, point: _at(5, 0)),
            _course('Long run', 900),
          ],
        ),
      );
      await tester.pump();
      expect(find.text('Long run'), findsNWidgets(2));
      expect(find.text('Short run'), findsNothing);
    });

    testWidgets('labels ignore pointers (long-press still reaches the map)', (
      tester,
    ) async {
      await tester.pumpWidget(_map(zoom: 15, courses: [_course('Pin', 500)]));
      await tester.pump();
      final ignore = find.descendant(
        of: find.byType(CourseLabelLayer),
        matching: find.byType(IgnorePointer),
      );
      expect(tester.widget<IgnorePointer>(ignore.first).ignoring, isTrue);
      expect(
        find.descendant(of: ignore.first, matching: find.text('Pin')),
        findsNWidgets(2),
      );
    });
  });
}
