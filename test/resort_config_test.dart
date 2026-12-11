import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yukiai/resorts.dart';
import 'package:yukiai/terrain_tiles.dart';

/// Cross-checks the app registry (lib/resorts.dart) against the generator
/// config (tool/resorts.json), so the two cannot drift without Python.
///
/// tool/resorts.json may list resorts the registry does not have yet
/// (generated, not yet shipped), but every registry resort must be there.
void main() {
  final config =
      jsonDecode(File('tool/resorts.json').readAsStringSync())
          as Map<String, dynamic>;
  final entries = [
    for (final e in config['resorts'] as List) e as Map<String, dynamic>,
  ];

  test('tool/resorts.json ids are unique', () {
    final ids = [for (final e in entries) e['id'] as String];
    expect(ids.toSet(), hasLength(ids.length));
  });

  for (final resort in kResorts) {
    group('resort ${resort.id} vs tool/resorts.json', () {
      final matches = entries.where((e) => e['id'] == resort.id).toList();

      test('has exactly one generator entry', () {
        expect(matches, hasLength(1));
      });
      if (matches.length != 1) return;
      final entry = matches.single;

      test('pistes asset path matches pistes.out', () {
        expect(
          resort.pistesAsset,
          (entry['pistes'] as Map<String, dynamic>)['out'],
        );
      });

      final hs = entry['hillshade'] as Map<String, dynamic>?;
      final pack = resort.hillshade;

      test('hillshade pack presence matches', () {
        expect(pack == null, hs == null);
      });
      if (pack == null || hs == null) return;

      test('hillshade directory matches hillshade.out_dir', () {
        expect(pack.directory, hs['out_dir']);
      });

      test('hillshade tile ranges match hillshade.bbox and zooms', () {
        final bbox = hs['bbox'] as Map<String, dynamic>;
        double v(String k) => (bbox[k] as num).toDouble();
        final expected = [
          for (final z in (hs['zooms'] as List).cast<int>())
            (
              z,
              tileXForLongitude(v('west'), z),
              tileXForLongitude(v('east'), z),
              tileYForLatitude(v('north'), z),
              tileYForLatitude(v('south'), z),
            ),
        ];
        final actual = [
          for (final r in pack.ranges) (r.zoom, r.minX, r.maxX, r.minY, r.maxY),
        ];
        expect(actual, expected);
      });
    });
  }
}
