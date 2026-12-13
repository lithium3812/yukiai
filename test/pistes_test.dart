import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:yukiai/pistes.dart';
import 'package:yukiai/resorts.dart';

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
      expect(lift.aerialway, 'chair_lift');
      // Optional direction fields are absent in this feature.
      expect(lift.eleBottom, isNull);
      expect(lift.eleTop, isNull);
      expect(lift.directionSource, isNull);
    });

    test('lift elevation and direction source parse', () {
      LiftLine parse(Map<String, dynamic> extra) => parseResortOverlay(
        _fc([
          _feature(
            {'kind': 'lift', 'name': 'x', ...extra},
            'LineString',
            [
              [138.28, 36.85],
              [138.29, 36.86],
            ],
          ),
        ]),
      ).lifts.single;

      final dem = parse({
        'ele_bottom': 918,
        'ele_top': 995,
        'direction_source': 'dem',
      });
      expect(dem.eleBottom, 918);
      expect(dem.eleTop, 995);
      expect(dem.directionSource, 'dem');

      // null elevations (no DEM data) and wrong types are tolerated.
      final fallback = parse({
        'ele_bottom': null,
        'ele_top': 1003.6,
        'direction_source': 'osm_order',
      });
      expect(fallback.eleBottom, isNull);
      expect(fallback.eleTop, 1004);
      expect(fallback.directionSource, 'osm_order');

      final bad = parse({'ele_bottom': '918', 'direction_source': 3});
      expect(bad.eleBottom, isNull);
      expect(bad.directionSource, isNull);
    });

    test('lift aerialway type parses; unnamed lifts are kept', () {
      List<LiftLine> parse(List<Map<String, dynamic>> props) =>
          parseResortOverlay(
            _fc([
              for (final p in props)
                _feature(
                  {'kind': 'lift', ...p},
                  'LineString',
                  [
                    [138.28, 36.85],
                    [138.29, 36.86],
                  ],
                ),
            ]),
          ).lifts;

      final lifts = parse([
        {'name': '東館山ゴンドラリフト', 'aerialway': 'gondola'},
        {'name': '竜王RW', 'aerialway': 'cable_car'},
        {'name': null, 'aerialway': 'chair_lift'},
        {'name': 'x'}, // no aerialway (older asset)
        {'name': 'y', 'aerialway': 7}, // wrong type
      ]);
      expect(lifts.map((l) => l.aerialway), [
        'gondola',
        'cable_car',
        'chair_lift',
        null,
        null,
      ]);
      // An unnamed lift is still a lift, drawn without a label.
      expect(lifts[2].name, isNull);
      expect(lifts[2].label, isNull);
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
        'easy': 0.40,
        'intermediate': 0.40,
        'advanced': 0.18,
        'expert': 0.20,
        'freeride': 0.20,
      };
      expected.forEach((difficulty, alpha) {
        final fill = PisteArea(
          difficulty: difficulty,
          outers: const [],
          holes: const [],
        ).fillColor;
        expect(fill.a, closeTo(alpha, 0.005), reason: difficulty);
        // Ceiling raised from < 0.3 (ADR-011) to <= 0.40 after the
        // on-device tuning of 2026-12-10 (easy/intermediate chosen at 0.40).
        expect(fill.a, lessThanOrEqualTo(0.40 + 1e-9), reason: difficulty);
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

    test('course_label Points become CourseLabels, [lng, lat] flipped', () {
      final overlay = parseResortOverlay(
        _fc([
          _feature(
            {
              'kind': 'course_label',
              'name': ' Sky View ',
              'difficulty': 'easy',
              'length_m': 1378,
            },
            'Point',
            [138.27257, 36.85332],
          ),
          _feature(
            {'kind': 'course_label', 'name': 'Untagged', 'difficulty': null},
            'Point',
            [138.1, 36.1],
          ),
        ]),
      );
      expect(overlay.isEmpty, isFalse);
      expect(overlay.areas, isEmpty);
      expect(overlay.lifts, isEmpty);
      final [sky, untagged] = overlay.courseLabels;
      expect(sky.name, 'Sky View');
      expect(sky.point, const LatLng(36.85332, 138.27257));
      expect(sky.length, 1378);
      expect(sky.difficulty, 'easy');
      expect(untagged.difficulty, isNull);
      expect(untagged.length, 0);
    });

    test('malformed course_label features are skipped', () {
      final overlay = parseResortOverlay(
        _fc([
          // Not a Point.
          _feature(
            {'kind': 'course_label', 'name': 'a'},
            'LineString',
            [
              [138.0, 36.0],
              [138.1, 36.1],
            ],
          ),
          // No or blank name.
          _feature({'kind': 'course_label'}, 'Point', [138.0, 36.0]),
          _feature(
            {'kind': 'course_label', 'name': ' '},
            'Point',
            [138.0, 36.0],
          ),
          _feature({'kind': 'course_label', 'name': 3}, 'Point', [138.0, 36.0]),
          // Bad coordinates.
          _feature({'kind': 'course_label', 'name': 'b'}, 'Point', [138.0]),
          _feature({'kind': 'course_label', 'name': 'c'}, 'Point', 'x'),
        ]),
      );
      expect(overlay.courseLabels, isEmpty);
    });

    test('assets without course labels still parse (no labels)', () {
      final overlay = parseResortOverlay(
        _fc([
          _feature(
            {'kind': 'piste', 'difficulty': 'easy'},
            'Polygon',
            [_square],
          ),
          _feature(
            {'kind': 'lift', 'name': 'No.1'},
            'LineString',
            [
              [138.0, 36.0],
              [138.1, 36.1],
            ],
          ),
        ]),
      );
      expect(overlay.areas, hasLength(1));
      expect(overlay.lifts, hasLength(1));
      expect(overlay.courseLabels, isEmpty);
    });
  });

  group('LiftLine style', () {
    // Guards against a regression to the old faint grey line
    // (#424242 at 0.55, 1.2 px), which read as a boundary, not a lift.
    test('core is opaque', () {
      expect(LiftLine.coreColor.a, 1.0);
    });

    // Advanced pistes share the lift's near-black hue (#212121), so the
    // lift stands out by opacity: an opaque core over translucent fills,
    // and never lighter than any piste base colour. The old #424242 line
    // fails both this and 'core is opaque'.
    test('core is opaque while every piste fill is translucent', () {
      for (final style in kLegendDifficulties) {
        expect(
          style.fill.a,
          lessThan(LiftLine.coreColor.a),
          reason: style.label,
        );
      }
    });

    test('core is no lighter than any piste base colour', () {
      final core = LiftLine.coreColor.computeLuminance();
      for (final style in kLegendDifficulties) {
        expect(
          core,
          lessThanOrEqualTo(style.base.computeLuminance()),
          reason: style.label,
        );
      }
    });

    test('casing is wider than core', () {
      expect(LiftLine.casingWidth, greaterThan(LiftLine.coreWidth));
    });
  });

  group('liftBottomStationPoints', () {
    test('returns only the bottom station of each lift, in lift order', () {
      const a = [
        LatLng(36.0, 138.0),
        LatLng(36.05, 138.05),
        LatLng(36.1, 138.1),
      ];
      const b = [LatLng(36.2, 138.2), LatLng(36.3, 138.3)];
      const overlay = ResortOverlay(
        areas: [],
        lifts: [
          LiftLine(name: 'a', points: a),
          LiftLine(name: 'b', points: b),
        ],
      );
      expect(liftBottomStationPoints(overlay), [a.first, b.first]);
      expect(liftBottomStationPoints(ResortOverlay.empty), isEmpty);
    });
  });

  group('LiftLine helpers', () {
    LiftLine lift(String? name, [List<LatLng>? points]) => LiftLine(
      name: name,
      points: points ?? const [LatLng(36.0, 138.0), LatLng(36.1, 138.1)],
    );

    test('label normalises names', () {
      expect(lift('No. 2').label, 'No.2');
      expect(lift('No.  2').label, 'No.2');
      expect(lift('  No.1 ').label, 'No.1');
      expect(lift('第5クワッド').label, '第5クワッド');
      expect(lift('Super Quad').label, 'Super Quad');
      expect(lift(null).label, isNull);
      expect(lift('').label, isNull);
      expect(lift('   ').label, isNull);
    });

    test('bottom and top are the first and last vertices', () {
      const points = [
        LatLng(36.0, 138.0),
        LatLng(36.01, 138.0),
        LatLng(36.02, 138.01),
      ];
      final l = lift('x', points);
      expect(l.bottom, points.first);
      expect(l.top, points.last);
    });

    test('midpoint is at half the length, not the middle vertex', () {
      const distance = Distance();
      // L-shape: short leg east (~90 m), long leg north (~333 m).
      const a = LatLng(36.0, 138.0);
      const b = LatLng(36.0, 138.001);
      const c = LatLng(36.003, 138.001);
      final ab = distance.as(LengthUnit.Meter, a, b);
      final bc = distance.as(LengthUnit.Meter, b, c);
      expect(bc, greaterThan(ab * 2));
      final half = (ab + bc) / 2;

      final mid = lift('x', const [a, b, c]).midpoint;
      expect(mid, isNot(b));
      // On the long (north) leg ...
      expect(mid.longitude, closeTo(138.001, 1e-9));
      expect(mid.latitude, greaterThan(b.latitude));
      expect(mid.latitude, lessThan(c.latitude));
      // ... at the right distance along the line.
      expect(distance.as(LengthUnit.Meter, b, mid), closeTo(half - ab, 0.5));
      expect(distance.as(LengthUnit.Meter, mid, c), closeTo(half, 0.5));
    });

    test('midpoint of a zero-length line is its first point', () {
      const p = LatLng(36.0, 138.0);
      expect(lift('x', const [p, p]).midpoint, p);
    });

    test('length is the sum of segment lengths', () {
      const distance = Distance();
      const a = LatLng(36.0, 138.0);
      const b = LatLng(36.0, 138.001);
      const c = LatLng(36.003, 138.001);
      final expected =
          distance.as(LengthUnit.Meter, a, b) +
          distance.as(LengthUnit.Meter, b, c);
      expect(lift('x', const [a, b, c]).length, closeTo(expected, 1e-6));
    });
  });

  // Checks that hold for every bundled resort pack. Per-resort pins
  // (Madarao's 14 named, DEM-oriented chair lifts) stay in their own
  // group below.
  for (final resort in kResorts) {
    group('bundled ${resort.id} asset', () {
      late ResortOverlay overlay;
      late Map<String, dynamic> raw;

      setUpAll(() {
        raw = jsonDecode(
          File(resort.pistesAsset!).readAsStringSync(),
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

      test('course labels: all parsed, unique, long enough, in bounds', () {
        final features = (raw['features'] as List).where(
          (f) => (f['properties'] as Map)['kind'] == 'course_label',
        );
        expect(overlay.courseLabels, isNotEmpty);
        expect(overlay.courseLabels, hasLength(features.length));
        final names = overlay.courseLabels.map((c) => c.name).toList();
        expect(names.toSet(), hasLength(names.length));
        for (final course in overlay.courseLabels) {
          // MIN_COURSE_LABEL_M in tool/fetch_pistes.py.
          expect(course.length, greaterThanOrEqualTo(150), reason: course.name);
          expect(
            resort.cameraBounds.contains(course.point),
            isTrue,
            reason: course.name,
          );
        }
      });

      test('every lift type is one the generator policy includes', () {
        // ADR-013 addendum (2026-12-11): tool/resorts.json defaults list
        // the included aerialway types, and a resort entry may override
        // them (key by key, as tool/resort_config.py policy() does); the
        // asset must stay within the resolved list.
        final config = jsonDecode(
          File('tool/resorts.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        final defaults = [
          for (final t
              in (config['defaults'] as Map)['lifts']['aerialway'] as List)
            t as String,
        ];
        expect(
          defaults,
          containsAll(['chair_lift', 'gondola', 'cable_car', 'mixed_lift']),
        );
        final entry = (config['resorts'] as List)
            .cast<Map<String, dynamic>>()
            .singleWhere((r) => r['id'] == resort.id);
        final override = (entry['lifts'] as Map?)?['aerialway'] as List?;
        final included = override == null
            ? defaults
            : [for (final t in override) t as String];
        for (final lift in overlay.lifts) {
          expect(included, contains(lift.aerialway), reason: '${lift.name}');
        }
      });

      test('every lift has a valid direction_source; DEM lifts rise', () {
        // ADR-014 / plan step D5: the generator records how it oriented
        // each lift. Where the DEM decided, the top must be higher.
        for (final lift in overlay.lifts) {
          expect(
            lift.directionSource,
            isIn(const ['dem', 'osm_station', 'osm_order']),
            reason: lift.name,
          );
          if (lift.directionSource == 'dem') {
            expect(lift.eleBottom, isNotNull, reason: lift.name);
            expect(lift.eleTop, isNotNull, reason: lift.name);
            expect(
              lift.eleTop!,
              greaterThan(lift.eleBottom!),
              reason: '${lift.name} rise',
            );
          }
        }
      });

      test('liftBottomStationPoints gives exactly one station per lift', () {
        final stations = liftBottomStationPoints(overlay);
        expect(stations, hasLength(overlay.lifts.length));
        for (var i = 0; i < overlay.lifts.length; i++) {
          expect(stations[i], overlay.lifts[i].points.first);
        }
      });

      test('everything lies inside the ADR-009 camera bounds', () {
        expect(resort.cameraBounds.contains(resort.center), isTrue);
        final points = [
          for (final area in overlay.areas)
            for (final ring in area.outers) ...ring,
          for (final lift in overlay.lifts) ...lift.points,
        ];
        expect(points, isNotEmpty);
        for (final p in points) {
          expect(resort.cameraBounds.contains(p), isTrue, reason: '$p');
        }
      });
    });
  }

  group('bundled Madarao asset (pins)', () {
    late ResortOverlay overlay;

    setUpAll(() {
      overlay = parseResortOverlay(
        jsonDecode(File(kMadarao.pistesAsset!).readAsStringSync())
            as Map<String, dynamic>,
      );
    });

    test('every lift has a label and labels are unique', () {
      // Pins today's data (14/14 named). If a regeneration brings unnamed
      // lifts, relax this deliberately (plan step 3e).
      final labels = [for (final lift in overlay.lifts) lift.label];
      expect(labels, everyElement(isNotNull));
      expect(labels.toSet(), hasLength(labels.length));
      expect(labels, contains('No.2'));
    });

    test('every lift is a chair lift', () {
      // Madarao today: 14 chair_lift (the policy check is generic above).
      expect(overlay.lifts.map((l) => l.aerialway), everyElement('chair_lift'));
    });

    test('bottom/top match the OSM station tags for spot-check lifts', () {
      // Lift direction plan §1.3: these three lifts carry
      // aerialway:station=bottom/top tags at both ends, and the DEM
      // rises bottom -> top on each (§1.2). If a regeneration flips a
      // lift, its boarding dot and arrowhead would swap ends. Kept as an
      // independent check on the generator's DEM orientation (step D5).
      const expected = {
        'No. 2': (
          bottom: LatLng(36.85094, 138.28347),
          top: LatLng(36.84633, 138.28003),
        ),
        'Super Quad': (
          bottom: LatLng(36.85041, 138.28478),
          top: LatLng(36.84343, 138.27873),
        ),
        'No.13': (
          bottom: LatLng(36.84622, 138.27488),
          top: LatLng(36.84133, 138.27531),
        ),
      };
      const distance = Distance();
      for (final MapEntry(key: name, value: ends) in expected.entries) {
        final lift = overlay.lifts.singleWhere((l) => l.name == name);
        expect(
          distance.as(LengthUnit.Meter, lift.bottom, ends.bottom),
          lessThan(2),
          reason: '$name bottom',
        );
        expect(
          distance.as(LengthUnit.Meter, lift.top, ends.top),
          lessThan(2),
          reason: '$name top',
        );
      }
    });

    test('every lift is DEM-oriented and rises bottom -> top', () {
      // ADR-014 / plan step D5: the generator samples GSI DEM at both
      // ends and orients each lift bottom -> top. All 14 Madarao lifts
      // have DEM data (the smallest rise is No.11, +67 m). A lift that
      // falls back to station tags or OSM order is unverified by
      // elevation; accept that deliberately, not by loosening this.
      expect(overlay.lifts, hasLength(14));
      for (final lift in overlay.lifts) {
        expect(lift.directionSource, 'dem', reason: lift.name);
        expect(lift.eleBottom, isNotNull, reason: lift.name);
        expect(lift.eleTop, isNotNull, reason: lift.name);
        expect(
          lift.eleTop! - lift.eleBottom!,
          greaterThanOrEqualTo(10),
          reason: '${lift.name} rise',
        );
      }
    });
  });

  group('bundled Shiga Kogen asset (pins)', () {
    late ResortOverlay overlay;

    setUpAll(() {
      overlay = parseResortOverlay(
        jsonDecode(File(kShigaKogen.pistesAsset!).readAsStringSync())
            as Map<String, dynamic>,
      );
    });

    test('35 lifts: 34 DEM-oriented, 1 OSM-order fallback', () {
      // Pins today's breakdown (step G7). The one fallback is
      // 一の瀬ダイヤモンドペア, too flat for the DEM to decide (1613 m vs
      // 1619 m), so it keeps OSM way order. If a regeneration changes
      // this, re-check the lift's direction against the official map.
      expect(overlay.lifts, hasLength(35));
      final bySource = <String?, int>{};
      for (final lift in overlay.lifts) {
        bySource[lift.directionSource] =
            (bySource[lift.directionSource] ?? 0) + 1;
      }
      expect(bySource, {'dem': 34, 'osm_order': 1});
      final fallback =
          overlay.lifts.singleWhere((l) => l.directionSource != 'dem');
      expect(fallback.name, '一の瀬ダイヤモンドペア');
    });
  });
}
