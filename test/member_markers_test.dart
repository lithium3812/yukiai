import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yukiai/member_markers.dart';

final _now = DateTime.utc(2026, 12, 13, 3, 0);

Future<void> _pump(WidgetTester tester, Widget marker) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(body: Center(child: marker)),
  ),
);

Color _dotColor(WidgetTester tester) {
  final dot = tester.widget<Container>(
    find.byKey(const ValueKey('friend-marker-dot')),
  );
  return (dot.decoration! as BoxDecoration).color!;
}

Color _arrowColor(WidgetTester tester) =>
    tester.widget<Icon>(find.byIcon(Icons.navigation)).color!;

double _arrowAngle(WidgetTester tester) {
  final rotate = tester.widget<Transform>(
    find.byKey(const ValueKey('self-marker-heading')),
  );
  // Rotation about z: transform = [cos -sin; sin cos].
  final m = rotate.transform;
  return math.atan2(m.entry(1, 0), m.entry(0, 0));
}

void main() {
  group('SelfMarker', () {
    testWidgets('renders a heading arrow, not a pin or a dot', (tester) async {
      await _pump(tester, SelfMarker(name: 'ゆき', updatedAt: _now, now: _now));
      expect(find.byKey(const ValueKey('self-marker')), findsOneWidget);
      expect(find.byIcon(Icons.navigation), findsOneWidget);
      expect(find.byIcon(Icons.location_pin), findsNothing);
      expect(find.byKey(const ValueKey('friend-marker-dot')), findsNothing);
    });

    testWidgets('shows name and freshness', (tester) async {
      await _pump(
        tester,
        SelfMarker(
          name: 'ゆき',
          updatedAt: _now.subtract(const Duration(minutes: 2)),
          now: _now,
        ),
      );
      expect(find.text('ゆき・2分前'), findsOneWidget);
      expect(_arrowColor(tester), kSelfColor);
    });

    testWidgets('fading stays orange, stale turns grey with last-seen time', (
      tester,
    ) async {
      await _pump(
        tester,
        SelfMarker(
          name: 'ゆき',
          updatedAt: _now.subtract(const Duration(minutes: 5)),
          now: _now,
        ),
      );
      expect(_arrowColor(tester), kSelfColor);

      await _pump(
        tester,
        SelfMarker(
          name: 'ゆき',
          updatedAt: _now.subtract(const Duration(minutes: 15)),
          now: _now,
        ),
      );
      expect(_arrowColor(tester), Colors.grey);
      expect(find.textContaining('ゆき・15分前（最終確認 '), findsOneWidget);
    });

    testWidgets('points up without a heading', (tester) async {
      await _pump(tester, SelfMarker(name: 'ゆき', updatedAt: _now, now: _now));
      expect(_arrowAngle(tester), closeTo(0, 1e-9));
    });

    testWidgets('rotates to the heading when one is given', (tester) async {
      await _pump(
        tester,
        SelfMarker(name: 'ゆき', updatedAt: _now, now: _now, headingDegrees: 90),
      );
      expect(_arrowAngle(tester), closeTo(math.pi / 2, 1e-9));
    });
  });

  group('FriendMarker', () {
    testWidgets('renders a dot, not an arrow or pin', (tester) async {
      await _pump(tester, FriendMarker(name: 'あい', updatedAt: _now, now: _now));
      expect(find.byKey(const ValueKey('friend-marker-dot')), findsOneWidget);
      expect(find.byIcon(Icons.navigation), findsNothing);
      expect(find.byIcon(Icons.location_pin), findsNothing);
      expect(find.byKey(const ValueKey('self-marker')), findsNothing);
      expect(find.text('あい・たった今'), findsOneWidget);
    });

    testWidgets('dot colour follows freshness: blue, faded, grey', (
      tester,
    ) async {
      await _pump(tester, FriendMarker(name: 'あい', updatedAt: _now, now: _now));
      expect(_dotColor(tester), Colors.blue);

      await _pump(
        tester,
        FriendMarker(
          name: 'あい',
          updatedAt: _now.subtract(const Duration(minutes: 5)),
          now: _now,
        ),
      );
      expect(_dotColor(tester), Colors.blue.withValues(alpha: 0.45));
      expect(find.text('あい・5分前'), findsOneWidget);

      await _pump(
        tester,
        FriendMarker(
          name: 'あい',
          updatedAt: _now.subtract(const Duration(minutes: 30)),
          now: _now,
        ),
      );
      expect(_dotColor(tester), Colors.grey);
      expect(find.textContaining('あい・30分前（最終確認 '), findsOneWidget);
    });
  });

  testWidgets('symbol centre is the marker box centre (sits on the point)', (
    tester,
  ) async {
    for (final marker in [
      SelfMarker(name: 'ゆき', updatedAt: _now, now: _now),
      FriendMarker(name: 'あい', updatedAt: _now, now: _now),
    ]) {
      await _pump(tester, marker);
      final box = tester.getRect(find.byType(marker.runtimeType));
      expect(box.size, const Size(kMemberMarkerWidth, kMemberMarkerHeight));
      final symbolKey = marker is SelfMarker
          ? const ValueKey('self-marker')
          : const ValueKey('friend-marker-dot');
      expect(tester.getCenter(find.byKey(symbolKey)), box.center);
      // The chip sits entirely above the symbol.
      final chip = tester.getRect(find.byType(Text));
      expect(chip.bottom, lessThanOrEqualTo(box.center.dy));
    }
  });

  group('validHeading', () {
    test('accepts a moving fix', () {
      expect(validHeading(heading: 123.4, speed: 3), 123.4);
      expect(validHeading(heading: 0, speed: 3), 0);
      expect(validHeading(heading: 360, speed: 3), 0);
    });

    test('rejects a slow or stationary fix (0.0 placeholder)', () {
      expect(validHeading(heading: 0, speed: 0), isNull);
      expect(
        validHeading(heading: 200, speed: kMinHeadingSpeed - 0.01),
        isNull,
      );
    });

    test('rejects invalid values', () {
      expect(validHeading(heading: -1, speed: 3), isNull);
      expect(validHeading(heading: 361, speed: 3), isNull);
      expect(validHeading(heading: double.nan, speed: 3), isNull);
      expect(validHeading(heading: 10, speed: double.nan), isNull);
    });
  });
}
