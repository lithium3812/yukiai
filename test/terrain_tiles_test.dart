import 'package:flutter_test/flutter_test.dart';
import 'package:yukiai/resorts.dart';
import 'package:yukiai/terrain_tiles.dart';

final HillshadePack _pack = kMadarao.hillshade!;

void main() {
  group('tile coordinate math', () {
    test('Madarao centre at zoom 14', () {
      expect(tileXForLongitude(138.2850, 14), 14485);
      expect(tileYForLatitude(36.8536, 14), 6385);
    });

    test('north-west corner of the bundled bbox at zoom 13', () {
      expect(tileXForLongitude(138.21, 13), 7241);
      expect(tileYForLatitude(36.92, 13), 3190);
    });
  });

  group('bundled coverage', () {
    test('resort centre is bundled at every bundled zoom', () {
      for (final z in [13, 14, 15]) {
        final x = tileXForLongitude(138.2850, z);
        final y = tileYForLatitude(36.8536, z);
        expect(
          isBundledHillshadeTile(_pack, z, x, y),
          isTrue,
          reason: 'zoom $z',
        );
      }
    });

    test('bbox corners are bundled at zoom 15', () {
      expect(isBundledHillshadeTile(_pack, 15, 28964, 12763), isTrue);
      expect(isBundledHillshadeTile(_pack, 15, 28977, 12777), isTrue);
    });

    test('outside the area or zoom range is not bundled', () {
      // Tokyo at zoom 14.
      final x = tileXForLongitude(139.767, 14);
      final y = tileYForLatitude(35.681, 14);
      expect(isBundledHillshadeTile(_pack, 14, x, y), isFalse);
      // Right place, unbundled zooms.
      expect(isBundledHillshadeTile(_pack, 12, 3621, 1596), isFalse);
      expect(isBundledHillshadeTile(_pack, 16, 57938, 25541), isFalse);
      // Just outside the zoom-13 range.
      expect(isBundledHillshadeTile(_pack, 13, 7240, 3192), isFalse);
      expect(isBundledHillshadeTile(_pack, 13, 7242, 3195), isFalse);
    });

    test('ranges match the declared zoom bounds', () {
      final zooms = _pack.ranges.map((r) => r.zoom).toList()..sort();
      expect(zooms, [13, 14, 15]);
      expect(_pack.minZoom, 13);
      expect(_pack.maxZoom, 15);
    });
  });

  group('asset paths', () {
    test('flat webp path format', () {
      expect(
        bundledHillshadeAssetPath(_pack, 14, 14485, 6385),
        'assets/terrain/madarao_hillshade/14-14485-6385.webp',
      );
    });
  });

  test('hillshade blends at reduced strength (a hint, not the main visual)', () {
    expect(kHillshadeOpacity, closeTo(0.23, 0.001));
  });
}
