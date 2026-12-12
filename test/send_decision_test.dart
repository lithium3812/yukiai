import 'package:flutter_test/flutter_test.dart';

import 'package:yukiai/send_decision.dart';

void main() {
  final t0 = DateTime(2026, 12, 15, 10, 0);
  // Madarao base area; +0.001 deg latitude is roughly 111 m.
  PositionFix fixAt(DateTime at, {double latOffset = 0}) =>
      PositionFix(latitude: 36.8536 + latOffset, longitude: 138.2850, at: at);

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

  group('heartbeatDue', () {
    test('never before the first send', () {
      expect(heartbeatDue(lastSent: null, now: t0), isFalse);
    });

    test('not due at 4:59 since the last sent fix', () {
      expect(
        heartbeatDue(
          lastSent: fixAt(t0),
          now: t0.add(const Duration(minutes: 4, seconds: 59)),
        ),
        isFalse,
      );
    });

    test('due at exactly 5:00 since the last sent fix', () {
      expect(
        heartbeatDue(
          lastSent: fixAt(t0),
          now: t0.add(const Duration(minutes: 5)),
        ),
        isTrue,
      );
    });

    test('agrees with shouldSendPosition on the stationary interval', () {
      expect(kStationaryResendInterval, const Duration(minutes: 5));
      final last = fixAt(t0);
      for (final elapsed in [
        kStationaryResendInterval - const Duration(seconds: 1),
        kStationaryResendInterval,
      ]) {
        final now = t0.add(elapsed);
        // A stationary fix taken now: sent exactly when a heartbeat is due.
        expect(
          shouldSendPosition(current: fixAt(now), lastSent: last, now: now),
          heartbeatDue(lastSent: last, now: now),
          reason: 'elapsed $elapsed',
        );
      }
    });
  });

  group('fixTimestamp', () {
    final now = t0;

    test('an earlier reported time is kept', () {
      final reported = now.subtract(const Duration(minutes: 7));
      expect(fixTimestamp(reported, now), reported);
    });

    test('a reported time ahead of the device clock is clamped to now', () {
      expect(fixTimestamp(now.add(const Duration(seconds: 3)), now), now);
    });

    test('an equal time is returned unchanged', () {
      expect(fixTimestamp(now, now), now);
    });
  });

  group('isFixAccurateEnough', () {
    bool ok(double accuracy, {bool hasAccuracy = true}) =>
        isFixAccurateEnough(accuracy: accuracy, hasAccuracy: hasAccuracy);

    test('a good GPS fix is accepted', () {
      expect(ok(8), isTrue);
    });

    test('exactly the 150 m limit is accepted', () {
      expect(ok(kMaxFixAccuracyMeters), isTrue);
    });

    test('anything coarser than 150 m is rejected', () {
      expect(ok(150.1), isFalse);
      expect(ok(500), isFalse);
    });

    test('unknown accuracy (platform reported none) is accepted', () {
      expect(ok(0, hasAccuracy: false), isTrue);
    });

    test('a reported 0 m accuracy is accepted', () {
      expect(ok(0), isTrue);
    });

    test('negative accuracy (iOS invalid fix) is rejected', () {
      expect(ok(-1), isFalse);
    });

    test('non-finite accuracy is rejected', () {
      expect(ok(double.nan), isFalse);
      expect(ok(double.infinity), isFalse);
    });
  });

  group('isFixNewer', () {
    final t = DateTime.utc(2026, 12, 12, 10);

    test('the first fix is always newer', () {
      expect(isFixNewer(at: t, lastAt: null), isTrue);
    });

    test('a later fix is newer', () {
      expect(
        isFixNewer(at: t.add(const Duration(seconds: 1)), lastAt: t),
        isTrue,
      );
    });

    test('a fix with the same time (replayed) is not newer', () {
      expect(isFixNewer(at: t, lastAt: t), isFalse);
    });

    test('an older cached fix is not newer', () {
      expect(
        isFixNewer(at: t.subtract(const Duration(minutes: 6)), lastAt: t),
        isFalse,
      );
    });
  });
}
