import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yukiai/member_markers.dart';

final _now = DateTime.utc(2026, 12, 13, 3, 0);

Future<void> _pump(
  WidgetTester tester,
  Widget marker, {
  TextScaler textScaler = TextScaler.noScaling,
}) => tester.pumpWidget(
  MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(textScaler: textScaler),
      child: Scaffold(body: Center(child: marker)),
    ),
  ),
);

/// The chip's text: name part + freshness part.
String _chipText(WidgetTester tester) {
  String part(String key) =>
      tester.widget<Text>(find.byKey(ValueKey(key))).data!;
  return part('member-marker-name') + part('member-marker-freshness');
}

/// True if [key]'s Text is laid out without ellipsis / truncation.
bool _fullyShown(WidgetTester tester, String key) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(RichText),
    ),
  );
  return !paragraph.didExceedMaxLines;
}

final _staleAt = _now.subtract(const Duration(minutes: 15));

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
      expect(_chipText(tester), 'ゆき・2分前');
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
      expect(_chipText(tester), startsWith('ゆき・15分前（最終確認 '));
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
      expect(_chipText(tester), 'あい・たった今');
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
      expect(_chipText(tester), 'あい・5分前');

      await _pump(
        tester,
        FriendMarker(
          name: 'あい',
          updatedAt: _now.subtract(const Duration(minutes: 30)),
          now: _now,
        ),
      );
      expect(_dotColor(tester), Colors.grey);
      expect(_chipText(tester), startsWith('あい・30分前（最終確認 '));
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
      final chip = tester.getRect(
        find.byKey(const ValueKey('member-marker-chip')),
      );
      expect(
        chip.bottom,
        lessThanOrEqualTo(box.center.dy - kMemberSymbolSize / 2),
      );
    }
  });

  group('chip label', () {
    testWidgets('stale freshness is shown in full, never truncated', (
      tester,
    ) async {
      for (final marker in [
        SelfMarker(name: 'ゆき', updatedAt: _staleAt, now: _now),
        FriendMarker(name: 'あい', updatedAt: _staleAt, now: _now),
      ]) {
        await _pump(tester, marker);
        final freshness = tester
            .widget<Text>(find.byKey(const ValueKey('member-marker-freshness')))
            .data!;
        expect(freshness, startsWith('・15分前（最終確認 '));
        expect(freshness, endsWith('）'));
        expect(_fullyShown(tester, 'member-marker-freshness'), isTrue);
        expect(_fullyShown(tester, 'member-marker-name'), isTrue);
        // The full stale chip is wider than the marker box: it is allowed
        // to extend past it instead of being cut.
        final chip = tester.getRect(
          find.byKey(const ValueKey('member-marker-chip')),
        );
        expect(chip.width, greaterThan(kMemberMarkerWidth));
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('a long name is ellipsized, the freshness is not', (
      tester,
    ) async {
      await _pump(
        tester,
        FriendMarker(name: 'とてもながいなまえのともだちです', updatedAt: _staleAt, now: _now),
      );
      expect(_fullyShown(tester, 'member-marker-name'), isFalse);
      expect(_fullyShown(tester, 'member-marker-freshness'), isTrue);
      expect(
        tester.getSize(find.byKey(const ValueKey('member-marker-name'))).width,
        lessThanOrEqualTo(kMemberNameMaxWidth),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('text scale 1.5: no overflow, chip not clipped, symbol on '
        'the point', (tester) async {
      for (final marker in [
        SelfMarker(name: 'ゆきのなまえ', updatedAt: _staleAt, now: _now),
        FriendMarker(name: 'あいのなまえ', updatedAt: _staleAt, now: _now),
      ]) {
        await _pump(tester, marker, textScaler: const TextScaler.linear(1.5));
        expect(tester.takeException(), isNull);
        expect(_fullyShown(tester, 'member-marker-freshness'), isTrue);

        final box = tester.getRect(find.byType(marker.runtimeType));
        expect(box.size, const Size(kMemberMarkerWidth, kMemberMarkerHeight));
        final symbolKey = marker is SelfMarker
            ? const ValueKey('self-marker')
            : const ValueKey('friend-marker-dot');
        expect(tester.getCenter(find.byKey(symbolKey)), box.center);

        final chip = tester.getRect(
          find.byKey(const ValueKey('member-marker-chip')),
        );
        final freshness = tester.getRect(
          find.byKey(const ValueKey('member-marker-freshness')),
        );
        // The chip grew to fit the scaled text instead of being cut to the
        // old 22 px slot, and still ends at the top of the symbol.
        expect(chip.height, greaterThan(kMemberLabelSlot));
        expect(freshness.top, greaterThanOrEqualTo(chip.top));
        expect(freshness.bottom, lessThanOrEqualTo(chip.bottom));
        expect(
          chip.bottom,
          moreOrLessEquals(box.center.dy - kMemberSymbolSize / 2),
        );
      }
    });

    testWidgets('chip paints above the symbol and its halo', (tester) async {
      await _pump(tester, SelfMarker(name: 'ゆき', updatedAt: _now, now: _now));
      final stack = tester.widget<Stack>(
        find
            .descendant(
              of: find.byType(SelfMarker),
              matching: find.byType(Stack),
            )
            .first,
      );
      // Later Stack children paint on top: symbol first, chip last.
      expect(stack.children.first, isA<SizedBox>());
      expect(stack.children.last, isA<Positioned>());
    });
  });

  group('validHeading', () {
    test('accepts a moving fix', () {
      expect(validHeading(heading: 123.4, speed: 3), 123.4);
      expect(validHeading(heading: 0, speed: 3), 0);
      expect(validHeading(heading: 360, speed: 3), 0);
    });

    test('speed exactly at the threshold is accepted', () {
      expect(validHeading(heading: 45, speed: kMinHeadingSpeed), 45);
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
      expect(validHeading(heading: 10, speed: -1), isNull);
      expect(validHeading(heading: double.infinity, speed: 3), isNull);
      expect(validHeading(heading: double.negativeInfinity, speed: 3), isNull);
      expect(validHeading(heading: 10, speed: double.infinity), isNull);
    });
  });

  group('headingChanged', () {
    test('first heading always updates', () {
      expect(headingChanged(null, 0), isTrue);
      expect(headingChanged(null, 123), isTrue);
    });

    test('ignores changes below the threshold', () {
      expect(headingChanged(100, 100), isFalse);
      expect(headingChanged(100, 102.9), isFalse);
      expect(headingChanged(100, 97.1), isFalse);
    });

    test('updates at and above the threshold', () {
      expect(headingChanged(100, 100 + kHeadingUpdateThreshold), isTrue);
      expect(headingChanged(100, 100 - kHeadingUpdateThreshold), isTrue);
      expect(headingChanged(100, 280), isTrue);
    });

    test('compares across north (359 -> 1 is 2 degrees)', () {
      expect(headingChanged(359, 1), isFalse);
      expect(headingChanged(1, 359), isFalse);
      expect(headingChanged(358, 2), isTrue);
    });
  });
}
