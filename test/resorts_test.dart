import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yukiai/resorts.dart';
import 'package:yukiai/terrain_tiles.dart';

void main() {
  final pubspec = File('pubspec.yaml').readAsLinesSync();

  /// Asset entries declared under flutter: assets: in pubspec.yaml.
  final declaredAssets = [
    for (final line in pubspec)
      if (RegExp(r'^\s+-\s+assets/').hasMatch(line))
        line.trim().substring(1).trim(),
  ];

  group('registry', () {
    test('is not empty and contains Madarao', () {
      expect(kResorts, isNotEmpty);
      expect(kResorts, contains(kMadarao));
    });

    test('has Madarao and Shiga Kogen, in picker order (Shiga plan G7)', () {
      expect(kResorts, [kMadarao, kShigaKogen]);
    });

    test('ids are unique and slug-shaped (same rule as the DB check)', () {
      final ids = [for (final r in kResorts) r.id];
      expect(ids.toSet(), hasLength(ids.length));
      for (final id in ids) {
        expect(id, matches(RegExp(r'^[a-z0-9_]{2,32}$')), reason: id);
      }
    });

    test('the default resort id is registered', () {
      expect(resortById(kDefaultResortId), isNotNull);
    });

    test('resortById finds known ids and returns null for unknown ones', () {
      for (final r in kResorts) {
        expect(resortById(r.id), same(r));
      }
      expect(resortById('madarao'), same(kMadarao));
      expect(resortById('no_such_resort'), isNull);
      expect(resortById(''), isNull);
    });
  });

  for (final resort in kResorts) {
    group('resort ${resort.id}', () {
      test('centre lies inside the camera bounds', () {
        expect(resort.cameraBounds.contains(resort.center), isTrue);
      });

      test('zooms are sane (ADR-009)', () {
        expect(resort.minZoom, lessThanOrEqualTo(resort.initialZoom));
        expect(resort.minZoom, greaterThanOrEqualTo(12));
      });

      test('pistes asset exists and is declared in pubspec.yaml', () {
        expect(resort.pistesAsset, isNotNull);
        expect(File(resort.pistesAsset!).existsSync(), isTrue);
        expect(declaredAssets, contains(resort.pistesAsset));
      });

      final pack = resort.hillshade;
      if (pack != null) {
        test('hillshade directory exists and is declared in pubspec.yaml', () {
          expect(Directory(pack.directory).existsSync(), isTrue);
          expect(declaredAssets, contains('${pack.directory}/'));
        });

        test('hillshade covers the centre at every pack zoom', () {
          for (final range in pack.ranges) {
            final z = range.zoom;
            final x = tileXForLongitude(resort.center.longitude, z);
            final y = tileYForLatitude(resort.center.latitude, z);
            expect(
              isBundledHillshadeTile(pack, z, x, y),
              isTrue,
              reason: 'zoom $z',
            );
            expect(
              File(bundledHillshadeAssetPath(pack, z, x, y)).existsSync(),
              isTrue,
              reason: 'zoom $z tile file',
            );
          }
        });

        test('one hillshade range per zoom', () {
          final zooms = [for (final r in pack.ranges) r.zoom];
          expect(zooms.toSet(), hasLength(zooms.length));
        });
      }
    });
  }

  group('Madarao entry (values moved from map_page.dart in R1)', () {
    test('centre, bounds and zooms are unchanged', () {
      expect(kMadarao.center.latitude, 36.8536);
      expect(kMadarao.center.longitude, 138.2850);
      expect(kMadarao.cameraBounds.south, 36.835);
      expect(kMadarao.cameraBounds.west, 138.248);
      expect(kMadarao.cameraBounds.north, 36.872);
      expect(kMadarao.cameraBounds.east, 138.305);
      expect(kMadarao.initialZoom, 14);
      expect(kMadarao.minZoom, 13);
    });

    test('min zoom matches the lowest hillshade zoom', () {
      expect(kMadarao.minZoom, kMadarao.hillshade!.minZoom);
    });

    test('asset paths keep the existing names', () {
      expect(kMadarao.pistesAsset, 'assets/madarao_pistes.geojson');
      expect(kMadarao.hillshade!.directory, 'assets/terrain/madarao_hillshade');
    });
  });

  group('Shiga Kogen entry (Shiga plan §2 option B, step G7)', () {
    test('centre, bounds and zooms are the curated values', () {
      expect(kShigaKogen.id, 'shiga_kogen');
      expect(kShigaKogen.shortName, '志賀高原');
      expect(kShigaKogen.center.latitude, 36.737);
      expect(kShigaKogen.center.longitude, 138.512);
      expect(kShigaKogen.cameraBounds.south, 36.707);
      expect(kShigaKogen.cameraBounds.west, 138.477);
      expect(kShigaKogen.cameraBounds.north, 36.786);
      expect(kShigaKogen.cameraBounds.east, 138.541);
      expect(kShigaKogen.initialZoom, 13.5);
      expect(kShigaKogen.minZoom, 13);
    });

    test('min zoom matches the lowest hillshade zoom', () {
      expect(kShigaKogen.minZoom, kShigaKogen.hillshade!.minZoom);
    });

    test('name and asset paths are the curated values', () {
      expect(kShigaKogen.name, '志賀高原（中央・焼額山・奥志賀）');
      expect(kShigaKogen.pistesAsset, 'assets/shiga_kogen_pistes.geojson');
      expect(
        kShigaKogen.hillshade!.directory,
        'assets/terrain/shiga_kogen_hillshade',
      );
    });
  });
}
