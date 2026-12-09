import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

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

  /// Soft fill colour. The intermediate blue is shifted toward indigo
  /// and kept pale so other members' pins stay the strongest blue.
  Color get fillColor {
    switch (difficulty) {
      case 'easy':
        return const Color(0xFF4CAF50).withValues(alpha: 0.16);
      case 'intermediate':
        return const Color(0xFF5C7CFA).withValues(alpha: 0.16);
      case 'advanced':
        return const Color(0xFFE53935).withValues(alpha: 0.14);
      case 'expert':
      case 'freeride':
        return const Color(0xFF37474F).withValues(alpha: 0.18);
      default:
        return Colors.grey.withValues(alpha: 0.10);
    }
  }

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
  const LiftLine({required this.name, required this.points});

  final String? name;
  final List<LatLng> points;

  static const Color color = Color(0x8C424242); // #424242 at 0.55
  static const double strokeWidth = 1.2;
}

/// Parsed resort overlay: piste areas (in draw order) and lifts.
class ResortOverlay {
  const ResortOverlay({required this.areas, required this.lifts});

  static const ResortOverlay empty = ResortOverlay(areas: [], lifts: []);

  final List<PisteArea> areas;
  final List<LiftLine> lifts;

  bool get isEmpty => areas.isEmpty && lifts.isEmpty;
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

/// Parses a GeoJSON FeatureCollection (as decoded by [jsonDecode]) into
/// piste areas and lifts. GeoJSON coordinates are [lng, lat]; they are
/// flipped to [LatLng] here.
///
/// Piste Polygon/MultiPolygon features become [PisteArea]s and lift
/// LineStrings become [LiftLine]s. Piste LineStrings (the old asset
/// format) and malformed features are skipped rather than crashing.
ResortOverlay parseResortOverlay(Map<String, dynamic> geojson) {
  final features = geojson['features'];
  if (features is! List) return ResortOverlay.empty;
  final areas = <PisteArea>[];
  final lifts = <LiftLine>[];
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
  return ResortOverlay(areas: areas, lifts: lifts);
}

/// Loads the bundled Madarao piste-area/lift overlay.
Future<ResortOverlay> loadMadaraoOverlay() async {
  final raw = await rootBundle.loadString('assets/madarao_pistes.geojson');
  return parseResortOverlay(jsonDecode(raw) as Map<String, dynamic>);
}
