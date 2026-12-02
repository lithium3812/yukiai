import 'package:flutter_test/flutter_test.dart';

import 'package:ski_meetup/send_decision.dart';

void main() {
  final t0 = DateTime(2026, 12, 15, 10, 0);
  // Madarao base area; +0.001 deg latitude is roughly 111 m.
  PositionFix fixAt(DateTime at, {double latOffset = 0}) => PositionFix(
    latitude: 36.8536 + latOffset,
    longitude: 138.2850,
    at: at,
  );

  group('shouldSendPosition', () {
    test('first fix always sends', () {
      expect(
        shouldSendPosition(current: fixAt(t0), lastSent: null, now: t0),
        isTrue,
      );
    });

    test('moved 30 m or more after 45 s sends', () {
      final last = fixAt(t0);
      final now = t0.add(const Duration(seconds: 50));
      expect(
        shouldSendPosition(
          current: fixAt(now, latOffset: 0.001),
          lastSent: last,
          now: now,
        ),
        isTrue,
      );
    });

    test('moved far but less than 45 s since last send does not send', () {
      final last = fixAt(t0);
      final now = t0.add(const Duration(seconds: 30));
      expect(
        shouldSendPosition(
          current: fixAt(now, latOffset: 0.001),
          lastSent: last,
          now: now,
        ),
        isFalse,
      );
    });

    test('barely moved after a minute does not send', () {
      final last = fixAt(t0);
      final now = t0.add(const Duration(minutes: 1));
      expect(
        shouldSendPosition(
          current: fixAt(now, latOffset: 0.00005), // ~5 m
          lastSent: last,
          now: now,
        ),
        isFalse,
      );
    });

    test('stationary for 5 minutes sends anyway', () {
      final last = fixAt(t0);
      final now = t0.add(const Duration(minutes: 5));
      expect(
        shouldSendPosition(current: fixAt(now), lastSent: last, now: now),
        isTrue,
      );
    });
  });
}
