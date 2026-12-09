import 'package:flutter_test/flutter_test.dart';

import 'package:yukiai/freshness.dart';

void main() {
  final now = DateTime(2026, 12, 15, 10, 30);

  group('freshnessLabel', () {
    test('under a minute is たった今', () {
      expect(
        freshnessLabel(now.subtract(const Duration(seconds: 40)), now),
        'たった今',
      );
    });

    test('minutes are shown as ○分前', () {
      expect(
        freshnessLabel(now.subtract(const Duration(minutes: 3)), now),
        '3分前',
      );
    });
  });

  group('freshnessTier', () {
    test('up to 3 minutes is fresh', () {
      expect(
        freshnessTier(now.subtract(const Duration(minutes: 3)), now),
        FreshnessTier.fresh,
      );
    });

    test('over 3 and up to 10 minutes is fading', () {
      expect(
        freshnessTier(now.subtract(const Duration(minutes: 4)), now),
        FreshnessTier.fading,
      );
      expect(
        freshnessTier(now.subtract(const Duration(minutes: 10)), now),
        FreshnessTier.fading,
      );
    });

    test('over 10 minutes is stale', () {
      expect(
        freshnessTier(now.subtract(const Duration(minutes: 11)), now),
        FreshnessTier.stale,
      );
    });
  });

  group('staleLabel', () {
    test('includes the absolute time of the last fix', () {
      final label = staleLabel(
        now.subtract(const Duration(minutes: 25)),
        now,
      );
      expect(label, contains('25分前'));
      expect(label, contains('10:05'));
    });
  });

  group('staleLabel with server (UTC) timestamps', () {
    test('shows the local clock time of the same instant', () {
      // As returned by get_state: a UTC timestamp with +00:00.
      final updatedAt = DateTime.parse('2026-12-15T01:05:00+00:00');
      expect(updatedAt.isUtc, isTrue);
      final local = updatedAt.toLocal();
      final hh = local.hour.toString().padLeft(2, '0');
      final mm = local.minute.toString().padLeft(2, '0');
      final label = staleLabel(
        updatedAt,
        updatedAt.add(const Duration(minutes: 25)),
      );
      expect(label, '25分前（最終確認 $hh:$mm）');
      // In Japan (TZ=Asia/Tokyo, as CI runs the tests) this is 10:05.
      if (DateTime.now().timeZoneOffset == const Duration(hours: 9)) {
        expect(label, contains('10:05'));
      }
    });
  });
}
