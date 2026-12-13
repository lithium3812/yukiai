import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'resorts.dart';

/// Map style and legend label for one or more OSM `piste:difficulty`
/// values. Shared by the piste fills and the map legend.
class DifficultyStyle {
  const DifficultyStyle({
    required this.difficulties,
    required this.label,
    required this.base,
    required this.alpha,
    this.hatched = false,
  });

  /// OSM difficulty values drawn with this style. The first one is the
  /// row's primary key (used for the legend swatch key).
  final List<String> difficulties;

  /// Legend label (Japanese UI text).
  final String label;

  /// Opaque base colour (used for the legend swatch border).
  final Color base;

  /// Fill alpha on the map.
  final double alpha;

  /// Whether the map and legend overlay a diagonal hatch on the fill
  /// (lib/hatch.dart). Used for advanced, whose black fill otherwise
  /// blends into the hillshade (decided 2026-12-10).
  final bool hatched;

  /// Translucent fill colour as drawn on the map.
  Color get fill => base.withValues(alpha: alpha);
}

/// Difficulty styles in legend order. Hues follow Madarao's official
/// piste map (decided 2026-12-10): green = beginner, red = intermediate,
/// black = advanced, purple = ungroomed (非圧雪), which the expert row
/// uses. Expert and freeride share one colour, hence one row.
const List<DifficultyStyle> kLegendDifficulties = [
  DifficultyStyle(
    difficulties: ['easy'],
    label: '初級',
    base: Color(0xFF4CAF50),
    alpha: 0.40,
  ),
  DifficultyStyle(
    difficulties: ['intermediate'],
    label: '中級',
    base: Color(0xFFE53935),
    alpha: 0.40,
  ),
  DifficultyStyle(
    difficulties: ['advanced'],
    label: '上級',
    base: Color(0xFF212121),
    alpha: 0.18,
    hatched: true,
  ),
  DifficultyStyle(
    difficulties: ['expert', 'freeride'],
    label: '最上級・非圧雪',
    base: Color(0xFF6A1B9A),
    alpha: 0.20,
  ),
];

/// The style for [difficulty], or null if it has no legend row.
DifficultyStyle? difficultyStyleFor(String? difficulty) {
  if (difficulty == null) return null;
  for (final style in kLegendDifficulties) {
    if (style.difficulties.contains(difficulty)) return style;
  }
  return null;
}

/// Piste areas of one difficulty from the bundled resort GeoJSON.
///
/// The generator (tool/fetch_pistes.py) merges every piste of one
/// difficulty into a single (Multi)Polygon, so translucent fills never
/// overlap within a difficulty. Each polygon part is one entry of
/// [outers]; [holes] has the same length and holds that part's holes.
class PisteArea {
  const PisteArea({
    required this.difficulty,
    required this.outers,
    required this.holes,
  });

  /// 'easy', 'intermediate', 'advanced', 'expert', 'freeride' or null.
  final String? difficulty;
  final List<List<LatLng>> outers;
  final List<List<List<LatLng>>> holes;

  /// Soft fill colour, from [kLegendDifficulties] so the map and the
  /// legend cannot drift apart. Unknown/untagged pistes get a faint grey.
  Color get fillColor =>
      difficultyStyleFor(difficulty)?.fill ??
      Colors.grey.withValues(alpha: 0.10);

  /// Draw order: easy first, so harder runs are tinted on top.
  int get drawOrder => switch (difficulty) {
    'easy' => 1,
    'intermediate' => 2,
    'advanced' => 3,
    'expert' => 4,
    'freeride' => 5,
    _ => 0,
  };
}

/// One lift line from the bundled resort GeoJSON.
class LiftLine {
  const LiftLine({
    required this.name,
    required this.points,
    this.aerialway,
    this.eleBottom,
    this.eleTop,
    this.directionSource,
  });

  /// OSM `name`. Null for an unnamed lift, which is drawn without a
  /// label (the generator includes unnamed chairlifts and gondolas).
  final String? name;

  /// OSM `aerialway` value: `chair_lift`, `gondola`, `cable_car` or
  /// `mixed_lift` (the types the generator includes; ADR-013 addendum,
  /// 2026-12-11). Null if the asset has none. Parsed but not used for
  /// rendering: every lift type is drawn the same for now.
  final String? aerialway;

  /// Vertices, bottom station first. The generator (tool/fetch_pistes.py)
  /// orients every lift bottom -> top, by DEM elevation where available
  /// (ADR-014).
  final List<LatLng> points;

  /// Bottom/top station elevation in whole metres from the GSI DEM, as
  /// baked in by the generator. Null if the asset has none. Not used for
  /// rendering.
  final int? eleBottom;
  final int? eleTop;

  /// How the generator decided the direction: `dem`, `osm_station` or
  /// `osm_order` (fallback, unverified). Null for assets without it.
  final String? directionSource;

  static final RegExp _noPrefix = RegExp(r'^No\.\s+');

  /// Label text: [name] trimmed, with a leading `No. ` collapsed to
  /// `No.` (OSM has `No. 2` next to `No.1`). Null if the name is absent
  /// or empty. Names are otherwise kept as OSM has them.
  String? get label {
    final trimmed = name?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed.replaceFirst(_noPrefix, 'No.');
  }

  /// Bottom station: the first vertex. The generator guarantees the
  /// order (see [directionSource]).
  LatLng get bottom => points.first;

  /// Top station. See [bottom] for the direction convention.
  LatLng get top => points.last;

  /// Polyline length in metres (sum of segment lengths).
  double get length {
    const distance = Distance();
    var total = 0.0;
    for (var i = 1; i < points.length; i++) {
      total += distance.as(LengthUnit.Meter, points[i - 1], points[i]);
    }
    return total;
  }

  /// The point at half the polyline's length (not the middle vertex;
  /// OSM vertices are unevenly spaced). Within a segment the point is
  /// interpolated linearly in lat/lng, which is exact enough for
  /// lift-length segments.
  LatLng get midpoint {
    const distance = Distance();
    final lengths = [
      for (var i = 1; i < points.length; i++)
        distance.as(LengthUnit.Meter, points[i - 1], points[i]),
    ];
    final total = lengths.fold<double>(0, (sum, l) => sum + l);
    if (total == 0) return points.first;
    var remaining = total / 2;
    for (var i = 0; i < lengths.length; i++) {
      final length = lengths[i];
      if (remaining <= length && length > 0) {
        final t = remaining / length;
        final a = points[i];
        final b = points[i + 1];
        return LatLng(
          a.latitude + (b.latitude - a.latitude) * t,
          a.longitude + (b.longitude - a.longitude) * t,
        );
      }
      remaining -= length;
    }
    return points.last; // floating-point leftovers
  }

  // Lift symbol: an opaque dark core on a wider white casing, so the
  // line reads as infrastructure over piste fills and hillshade rather
  // than as a faint boundary line.

  /// Core line colour (#212121, opaque).
  static const Color coreColor = Color(0xFF212121);

  /// Core line width in logical pixels.
  static const double coreWidth = 2.0;

  /// Casing colour, drawn under the core.
  static const Color casingColor = Color(0xFFFFFFFF);

  /// Casing width in logical pixels (wider than [coreWidth]).
  static const double casingWidth = 4.5;

  /// Station dot radius in logical pixels (not metres).
  static const double stationRadius = 4.0;

  /// Bottom-station dot fill. Only the bottom (boarding) station gets a
  /// dot; the top station is drawn as an arrowhead pointing uphill
  /// (lib/lift_direction.dart).
  static const Color stationColor = coreColor;

  /// Station dot border colour and width.
  static const Color stationBorderColor = casingColor;
  static const double stationBorderWidth = 1.5;
}

/// Station dot positions: the bottom station ([LiftLine.bottom]) of
/// every lift, in lift order. The top station gets an arrowhead instead
/// (LiftDirectionLayer in lib/lift_direction.dart).
List<LatLng> liftBottomStationPoints(ResortOverlay overlay) => [
  for (final lift in overlay.lifts) lift.bottom,
];

/// One course-name label anchor from the bundled resort GeoJSON
/// (`kind: "course_label"`). The generator emits one per course name,
/// anchored on the course's longest OSM way (tool/fetch_pistes.py
/// course_labels()); the merged piste areas themselves carry no names.
class CourseLabel {
  const CourseLabel({
    required this.name,
    required this.point,
    required this.length,
    this.difficulty,
  });

  /// Course name as OSM has it, trimmed by the generator.
  final String name;

  /// Label anchor (the label is centred on it).
  final LatLng point;

  /// Length in metres of the course's longest way; longer courses win
  /// label collisions.
  final double length;

  /// `piste:difficulty` of that way, or null if untagged.
  final String? difficulty;
}

/// Parsed resort overlay: piste areas (in draw order), lifts and
/// course-name label anchors.
class ResortOverlay {
  const ResortOverlay({
    required this.areas,
    required this.lifts,
    this.courseLabels = const [],
  });

  static const ResortOverlay empty = ResortOverlay(areas: [], lifts: []);

  final List<PisteArea> areas;
  final List<LiftLine> lifts;

  /// Empty for assets generated before course labels existed.
  final List<CourseLabel> courseLabels;

  bool get isEmpty => areas.isEmpty && lifts.isEmpty && courseLabels.isEmpty;
}

/// Parses a GeoJSON ring ([lng, lat] pairs) into [LatLng]s, dropping a
/// closing vertex that repeats the first one. Returns null if the ring
/// is malformed.
List<LatLng>? _parsePoints(Object? coordinates) {
  if (coordinates is! List) return null;
  final points = <LatLng>[];
  for (final pair in coordinates) {
    if (pair is! List || pair.length < 2) return null;
    final lng = pair[0];
    final lat = pair[1];
    if (lng is! num || lat is! num) return null;
    points.add(LatLng(lat.toDouble(), lng.toDouble()));
  }
  return points;
}

List<LatLng>? _parseRing(Object? coordinates) {
  final points = _parsePoints(coordinates);
  if (points == null) return null;
  if (points.length > 1 && points.first == points.last) points.removeLast();
  return points.length >= 3 ? points : null;
}

/// Adds one GeoJSON Polygon (outer ring + holes) to the lists.
/// Malformed polygons are skipped; malformed holes are dropped.
void _addPolygon(
  Object? rings,
  List<List<LatLng>> outers,
  List<List<List<LatLng>>> holes,
) {
  if (rings is! List || rings.isEmpty) return;
  final outer = _parseRing(rings.first);
  if (outer == null) return;
  outers.add(outer);
  holes.add([for (final ring in rings.skip(1)) ?_parseRing(ring)]);
}

int? _wholeMetres(Object? value) => value is num ? value.round() : null;

/// Parses a GeoJSON FeatureCollection (as decoded by [jsonDecode]) into
/// piste areas and lifts. GeoJSON coordinates are [lng, lat]; they are
/// flipped to [LatLng] here.
///
/// Piste Polygon/MultiPolygon features become [PisteArea]s, lift
/// LineStrings become [LiftLine]s and `course_label` Points become
/// [CourseLabel]s. Piste LineStrings (the old asset format) and
/// malformed features are skipped rather than crashing.
ResortOverlay parseResortOverlay(Map<String, dynamic> geojson) {
  final features = geojson['features'];
  if (features is! List) return ResortOverlay.empty;
  final areas = <PisteArea>[];
  final lifts = <LiftLine>[];
  final courseLabels = <CourseLabel>[];
  for (final feature in features) {
    if (feature is! Map<String, dynamic>) continue;
    final geometry = feature['geometry'];
    if (geometry is! Map<String, dynamic>) continue;
    final properties = feature['properties'] is Map<String, dynamic>
        ? feature['properties'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final kind = properties['kind'] is String
        ? properties['kind'] as String
        : 'piste';
    final type = geometry['type'];
    final coordinates = geometry['coordinates'];

    if (kind == 'lift') {
      if (type != 'LineString') continue;
      final points = _parsePoints(coordinates);
      if (points == null || points.length < 2) continue;
      lifts.add(
        LiftLine(
          name: properties['name'] is String
              ? properties['name'] as String
              : null,
          points: points,
          aerialway: properties['aerialway'] is String
              ? properties['aerialway'] as String
              : null,
          eleBottom: _wholeMetres(properties['ele_bottom']),
          eleTop: _wholeMetres(properties['ele_top']),
          directionSource: properties['direction_source'] is String
              ? properties['direction_source'] as String
              : null,
        ),
      );
      continue;
    }

    if (kind == 'course_label') {
      if (type != 'Point' || coordinates is! List) continue;
      final point = _parsePoints([coordinates]);
      final name = properties['name'];
      final length = properties['length_m'];
      if (point == null || name is! String || name.trim().isEmpty) continue;
      courseLabels.add(
        CourseLabel(
          name: name.trim(),
          point: point.single,
          length: length is num ? length.toDouble() : 0,
          difficulty: properties['difficulty'] is String
              ? properties['difficulty'] as String
              : null,
        ),
      );
      continue;
    }

    if (kind != 'piste') continue;
    final outers = <List<LatLng>>[];
    final holes = <List<List<LatLng>>>[];
    if (type == 'Polygon') {
      _addPolygon(coordinates, outers, holes);
    } else if (type == 'MultiPolygon' && coordinates is List) {
      for (final polygon in coordinates) {
        _addPolygon(polygon, outers, holes);
      }
    } else {
      continue; // e.g. a piste LineString from the old asset format
    }
    if (outers.isEmpty) continue;
    areas.add(
      PisteArea(
        difficulty: properties['difficulty'] is String
            ? properties['difficulty'] as String
            : null,
        outers: outers,
        holes: holes,
      ),
    );
  }
  areas.sort((a, b) => a.drawOrder.compareTo(b.drawOrder));
  return ResortOverlay(areas: areas, lifts: lifts, courseLabels: courseLabels);
}

/// Loads [resort]'s bundled piste-area/lift overlay; empty if the resort
/// has no pistes asset (the dev-only Tokyo test area).
Future<ResortOverlay> loadResortOverlay(Resort resort) async {
  final asset = resort.pistesAsset;
  if (asset == null) return ResortOverlay.empty;
  final raw = await rootBundle.loadString(asset);
  return parseResortOverlay(jsonDecode(raw) as Map<String, dynamic>);
}
