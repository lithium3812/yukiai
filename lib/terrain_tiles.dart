import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';

/// Bundled pseudo-3D terrain (stage 1): GSI hillshade tiles per resort
/// (see [HillshadePack] and lib/resorts.dart), shipped as app assets so
/// the layer works offline.
///
/// Source: 地理院タイル 陰影起伏図 (hillshade), Geospatial Information
/// Authority of Japan — https://cyberjapandata.gsi.go.jp/xyz/hillshademap/
/// Tiles were downloaded and converted to grayscale WebP by
/// tool/fetch_terrain_tiles.py; keep each pack's coverage ranges in sync
/// with that script.
///
/// GSI publishes no standalone contour-line tile layer (contours are
/// baked into its standard/pale basemaps), so this layer is hillshade
/// only for now.

/// Inclusive tile-coordinate range bundled for one zoom level.
class TileRange {
  const TileRange({
    required this.zoom,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
  });

  final int zoom;
  final int minX;
  final int maxX;
  final int minY;
  final int maxY;

  bool contains(int z, int x, int y) =>
      z == zoom && x >= minX && x <= maxX && y >= minY && y <= maxY;
}

/// One resort's bundled hillshade pack: an asset directory of flat
/// `z-x-y.webp` files plus the tile ranges it covers.
class HillshadePack {
  const HillshadePack({required this.directory, required this.ranges});

  /// Asset directory, without a trailing slash, e.g.
  /// 'assets/terrain/madarao_hillshade'.
  final String directory;

  /// Bundled tile ranges, one per zoom level.
  final List<TileRange> ranges;

  /// Lowest zoom with bundled tiles.
  int get minZoom => ranges.map((r) => r.zoom).reduce((a, b) => a < b ? a : b);

  /// Highest zoom with bundled tiles.
  int get maxZoom => ranges.map((r) => r.zoom).reduce((a, b) => a > b ? a : b);
}

/// Opacity the hillshade is blended at over the base map when the
/// pseudo-3D toggle is on. Kept low so relief reads as a hint and does
/// not compete with pistes, lifts and pins (0.45 before 2026-12-09, 0.40
/// until tuned on device on 2026-12-10).
const double kHillshadeOpacity = 0.23;

/// XYZ tile X for a longitude at [zoom] (Web Mercator / slippy map).
int tileXForLongitude(double longitude, int zoom) {
  final n = math.pow(2, zoom).toDouble();
  return ((longitude + 180.0) / 360.0 * n).floor();
}

/// XYZ tile Y for a latitude at [zoom] (Web Mercator / slippy map).
int tileYForLatitude(double latitude, int zoom) {
  final n = math.pow(2, zoom).toDouble();
  final rad = latitude * math.pi / 180.0;
  final y =
      (1.0 - math.log(math.tan(rad) + 1.0 / math.cos(rad)) / math.pi) /
      2.0 *
      n;
  return y.floor();
}

/// Whether [pack] bundles a hillshade tile for this tile coordinate.
bool isBundledHillshadeTile(HillshadePack pack, int z, int x, int y) =>
    pack.ranges.any((r) => r.contains(z, x, y));

/// Asset path of a bundled hillshade tile in [pack]. Flat file names are
/// used because Flutter asset directories are not recursive.
String bundledHillshadeAssetPath(HillshadePack pack, int z, int x, int y) =>
    '${pack.directory}/$z-$x-$y.webp';

/// A 1x1 fully transparent PNG, served for tiles outside the bundled
/// pack so the map gracefully falls back to the plain 2D base map.
final Uint8List kTransparentTilePng = Uint8List.fromList(const [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, //
  0, 0, 0, 1, 0, 0, 0, 1, 8, 4, 0, 0, 0, 181, 28, 12, 2, //
  0, 0, 0, 11, 73, 68, 65, 84, 120, 218, 99, 100, 96, 0, 0, 0, 6, //
  0, 2, 48, 129, 208, 47, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
]);

/// Serves [pack]'s bundled hillshade tiles from assets; transparent
/// tiles everywhere else (outside the pack's area or zoom range).
class BundledHillshadeTileProvider extends TileProvider {
  BundledHillshadeTileProvider(this.pack);

  final HillshadePack pack;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final z = coordinates.z;
    final x = coordinates.x;
    final y = coordinates.y;
    if (isBundledHillshadeTile(pack, z, x, y)) {
      return AssetImage(bundledHillshadeAssetPath(pack, z, x, y));
    }
    return MemoryImage(kTransparentTilePng);
  }
}
