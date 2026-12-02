import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

/// One piste or lift line from the bundled resort GeoJSON.
class ResortLine {
  const ResortLine({
    required this.kind,
    required this.name,
    required this.difficulty,
    required this.points,
  });

  /// 'piste' or 'lift'.
  final String kind;
  final String? name;
  final String? difficulty;
  final List<LatLng> points;

  bool get isLift => kind == 'lift';

  Color get color {
    if (isLift) return Colors.grey.shade600;
    switch (difficulty) {
      case 'easy':
        return Colors.green;
      case 'intermediate':
        return Colors.blue;
      case 'advanced':
        return Colors.red;
      case 'expert':
      case 'freeride':
        return Colors.black;
      default:
        return Colors.grey;
    }
  }

  double get strokeWidth => isLift ? 1.5 : 3.0;
}

/// Parses a GeoJSON FeatureCollection of LineStrings (as decoded by
/// [jsonDecode]) into resort lines. GeoJSON coordinates are
/// [lng, lat]; they are flipped to [LatLng] here.
List<ResortLine> parseResortLines(Map<String, dynamic> geojson) {
  final lines = <ResortLine>[];
  final features = geojson['features'];
  if (features is! List) return lines;
  for (final feature in features) {
    if (feature is! Map<String, dynamic>) continue;
    final geometry = feature['geometry'];
    if (geometry is! Map<String, dynamic>) continue;
    if (geometry['type'] != 'LineString') continue;
    final coordinates = geometry['coordinates'];
    if (coordinates is! List) continue;
    final points = <LatLng>[];
    for (final pair in coordinates) {
      if (pair is List && pair.length >= 2) {
        final lng = (pair[0] as num).toDouble();
        final lat = (pair[1] as num).toDouble();
        points.add(LatLng(lat, lng));
      }
    }
    if (points.length < 2) continue;
    final properties =
        feature['properties'] as Map<String, dynamic>? ?? const {};
    lines.add(
      ResortLine(
        kind: properties['kind'] as String? ?? 'piste',
        name: properties['name'] as String?,
        difficulty: properties['difficulty'] as String?,
        points: points,
      ),
    );
  }
  return lines;
}

/// Loads the bundled Madarao piste/lift overlay.
Future<List<ResortLine>> loadMadaraoLines() async {
  final raw = await rootBundle.loadString('assets/madarao_pistes.geojson');
  return parseResortLines(jsonDecode(raw) as Map<String, dynamic>);
}
