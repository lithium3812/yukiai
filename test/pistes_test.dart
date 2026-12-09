import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:yukiai/map_page.dart';
import 'package:yukiai/pistes.dart';

Map<String, dynamic> _fc(List<Object> features) => {
  'type': 'FeatureCollection',
  'features': features,
};

Map<String, dynamic> _feature(
  Map<String, dynamic> properties,
  String type,
  Object coordinates,
) => {
  'type': 'Feature',
  'properties': properties,
  'geometry': {'type': type, 'coordinates': coordinates},
};

const _square = [
  [138.0, 36.0],
  [138.1, 36.0],
  [138.1, 36.1],
  [138.0, 36.1],
  [138.0, 36.0],
];
const _hole = [
  [138.02, 36.02],
  [138.02, 36.04],
  [138.04, 36.04],
  [138.02, 36.02],
];

void main() {
  group('parseResortOverlay', () {
    test('Polygon gives an outer ring plus holes, [lng, lat] flipped', () {
      final overlay = parseResortOverlay(
        _fc([
          _feature(
            {'kind': 'piste', 'difficulty': 'easy'},
            'Polygon',
            [_square, _hole],
          ),
        ]),
      );
      expect(overlay.areas, hasLength(1));
      final area = overlay.areas.single;
      expect(area.difficulty, 'easy');
      expect(area.outers, hasLength(1));
      // Closing vertex that repeats the first one is dropped.
      expect(area.outers.single, hasLength(4));
      expect(area.outers.single.first, const LatLng(36.0, 138.0));
      expect(area.outers.single[1], const LatLng(36.0, 138.1));
      expect(area.holes, hasLength(1));
      expect(area.holes.single, hasLength(1));
      expect(area.holes.single.single, hasLength(3));
      expect(area.holes.single.single.first, const LatLng(36.02, 138.02));
    });

    test('MultiPolygon gives several parts with matching holes', () {
      final overlay = parseResortOverlay(
        _fc([
          _feature(
            {'kind': 'piste', 'difficulty': 'expert'},
            'MultiPolygon',
            [
              [_square, _hole],
              [_square],
            ],
          ),
        ]),
      );
      final area = overlay.areas.single;
      expect(area.outers, hasLength(2));
      expect(area.holes, hasLength(2));
      expect(area.holes[0], hasLength(1));
      expect(area.holes[1], isEmpty);
    });

    test('lift LineString parses into a LiftLine', () {
      final overlay = parseResortOverlay(
        _fc([
          _feature(
            {'kind': 'lift', 'name': 'No.1', 'aerialway': 'chair_lift'},
            'LineString',
            [
              [138.28, 36.85],
              [138.29, 36.86],
            ],
          ),
        ]),
      );
      expect(overlay.areas, isEmpty);
      final lift = overlay.lifts.single;
      expect(lift.name, 'No.1');
      expect(lift.points, const [LatLng(36.85, 138.28), LatLng(36.86, 138.29)]);
    });

    test('piste LineStrings and malformed features are skipped', () {
      final overlay = parseResortOverlay(
        _fc([
          // Old asset format: piste as a line.
          _feature(
            {'kind': 'piste', 'difficulty': 'easy'},
            'LineString',
            [
              [138.0, 36.0],
              [138.1, 36.1],
            ],
          ),
          // Too few points for a ring.
          _feature(
            {'kind': 'piste'},
            'Polygon',
            [
              [
                [138.0, 36.0],
                [138.1, 36.1],
              ],
            ],
          ),
          // Non-numeric coordinates.
          _feature(
            {'kind': 'piste'},
            'Polygon',
            [
              [
                ['a', 'b'],
                [138.1, 36.0],
                [138.1, 36.1],
              ],
            ],
          ),
          // Lift with a single point.
          _feature(
            {'kind': 'lift'},
            'LineString',
            [
              [138.0, 36.0],
            ],
          ),
          // No geometry / not a map.
          {
            'type': 'Feature',
            'properties': {'kind': 'piste'},
          },
          'not a feature',
        ]),
      );
      expect(overlay.isEmpty, isTrue);
    });

    test('unknown difficulty gets the grey fallback colour', () {
      final overlay = parseResortOverlay(
        _fc([
          _feature({'kind': 'piste'}, 'Polygon', [_square]),
          _feature(
            {'kind': 'piste', 'difficulty': 'novice'},
            'Polygon',
            [_square],
          ),
        ]),
      );
      expect(overlay.areas, hasLength(2));
      for (final area in overlay.areas) {
        expect(
          area.fillColor,
          isNot(
            const PisteArea(
              difficulty: 'easy',
              outers: [],
              holes: [],
            ).fillColor,
          ),
        );
        expect(area.fillColor.a, closeTo(0.10, 0.005));
      }
    });

    test('difficulty fills stay translucent (shadow-like, ADR-007)', () {
      const expected = {
        'easy': 0.20,
        'intermediate': 0.20,
        'advanced': 0.18,
        'expert': 0.22,
        'freeride': 0.22,
      };
      expected.forEach((difficulty, alpha) {
        final fill = PisteArea(
          difficulty: difficulty,
          outers: const [],
          holes: const [],
        ).fillColor;
        expect(fill.a, closeTo(alpha, 0.005), reason: difficulty);
        expect(fill.a, lessThan(0.3), reason: difficulty);
      });
    });

    test('areas are ordered easy to expert so harder runs draw on top', () {
      final overlay = parseResortOverlay(
        _fc([
          for (final d in ['expert', 'easy', 'advanced', 'intermediate'])
            _feature({'kind': 'piste', 'difficulty': d}, 'Polygon', [_square]),
        ]),
      );
      expect(overlay.areas.map((a) => a.difficulty), [
        'easy',
        'intermediate',
        'advanced',
        'expert',
      ]);
    });

    test('a collection without features gives an empty overlay', () {
      expect(parseResortOverlay({'type': 'FeatureCollection'}).isEmpty, isTrue);
    });
  });

  group('bundled Madarao asset', () {
    late ResortOverlay overlay;
    late Map<String, dynamic> raw;

    setUpAll(() {
      raw = jsonDecode(
        File('assets/madarao_pistes.geojson').readAsStringSync(),
      ) as Map<String, dynamic>;
      overlay = parseResortOverlay(raw);
    });

    test('has piste areas, no piste LineStrings, and valid lifts', () {
      expect(overlay.areas, isNotEmpty);
      for (final feature in raw['features'] as List) {
        final kind = (feature['properties'] as Map)['kind'];
        final type = (feature['geometry'] as Map)['type'];
        if (kind == 'piste') expect(type, isNot('LineString'));
      }
      expect(overlay.lifts, isNotEmpty);
      for (final lift in overlay.lifts) {
        expect(lift.points.length, greaterThanOrEqualTo(2));
      }
    });

    test('everything lies inside the ADR-009 camera bounds', () {
      expect(kMadaraoCameraBounds.contains(kMadaraoCenter), isTrue);
      final points = [
        for (final area in overlay.areas)
          for (final ring in area.outers) ...ring,
        for (final lift in overlay.lifts) ...lift.points,
      ];
      expect(points, isNotEmpty);
      for (final p in points) {
        expect(kMadaraoCameraBounds.contains(p), isTrue, reason: '$p');
      }
    });
  });
}
