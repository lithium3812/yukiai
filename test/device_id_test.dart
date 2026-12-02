import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ski_meetup/device_id.dart';

void main() {
  group('generateUuidV4', () {
    test('produces a valid UUID v4 string', () {
      expect(isUuidV4(generateUuidV4()), isTrue);
    });

    test('produces different values on each call', () {
      final ids = {for (var i = 0; i < 100; i++) generateUuidV4(Random(i))};
      expect(ids.length, 100);
    });
  });

  group('isUuidV4', () {
    test('rejects non-v4 and malformed values', () {
      expect(isUuidV4(''), isFalse);
      expect(isUuidV4('not-a-uuid'), isFalse);
      // Version digit is 1, not 4.
      expect(isUuidV4('123e4567-e89b-12d3-a456-426614174000'), isFalse);
      // Variant digit must be 8, 9, a or b.
      expect(isUuidV4('123e4567-e89b-42d3-c456-426614174000'), isFalse);
    });
  });

  group('DeviceIdStore', () {
    test('generates an ID on first use and persists it', () async {
      SharedPreferences.setMockInitialValues({});
      final store = DeviceIdStore();

      final id = await store.getOrCreate();

      expect(isUuidV4(id), isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('device_id'), id);
    });

    test('is stable across reads (generated only once)', () async {
      SharedPreferences.setMockInitialValues({});
      var generations = 0;
      final store = DeviceIdStore(
        generate: () {
          generations++;
          return generateUuidV4();
        },
      );

      final first = await store.getOrCreate();
      final second = await store.getOrCreate();
      final third = await DeviceIdStore().getOrCreate();

      expect(second, first);
      expect(third, first);
      expect(generations, 1);
    });

    test('keeps an existing valid stored ID', () async {
      const existing = '123e4567-e89b-42d3-a456-426614174000';
      SharedPreferences.setMockInitialValues({'device_id': existing});

      expect(await DeviceIdStore().getOrCreate(), existing);
    });

    test('replaces a corrupted stored value with a fresh ID', () async {
      SharedPreferences.setMockInitialValues({'device_id': 'garbage'});

      final id = await DeviceIdStore().getOrCreate();

      expect(isUuidV4(id), isTrue);
      expect(id, isNot('garbage'));
    });
  });
}
