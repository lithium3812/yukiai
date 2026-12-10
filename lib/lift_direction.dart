import 'dart:math' as math;

import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'pistes.dart';

// Lift direction geometry (plan: .cc-runs/lift-direction-plan.md §2).
// An arrowhead at the top station replaces the top dot, and from
// kLiftChevronMinZoom open chevrons along the line point uphill.
// Everything here is pure: screen-space helpers work on [Offset]s in
// the map's non-rotated pixel space, so the rendering layer (a later
// step) can call them per frame and tests need no map.
//
// Angle convention for every helper: radians in screen space,
// atan2(dy, dx) with y pointing down. 0 = east (right), pi/2 = south
// (down), -pi/2 = north (up).

// --- Arrowhead (plan §2.2) ---

/// Arrowhead length along the line, in logical pixels. The tip sits on
/// the top-station vertex.
const double kLiftArrowLength = 10;

/// Arrowhead base width across the line, in logical pixels.
const double kLiftArrowBaseWidth = 9;

/// Stroke width of the white casing drawn under the arrowhead fill
/// (half of it, 1.5 px, shows outside the fill like the dot border).
const double kLiftArrowCasingWidth = 3;

/// Arrowhead fill and casing colours: the lift line's core and casing.
const Color kLiftArrowColor = LiftLine.coreColor;
const Color kLiftArrowCasingColor = LiftLine.casingColor;

/// How far back from the top station (ground metres along the
/// polyline) the arrowhead's orientation chord starts.
const double kLiftArrowBackoffMeters = 25;

// --- Chevrons (plan §2.3) ---

/// Chevrons are drawn from this zoom up. Below it both ends of a lift
/// are nearly always on screen, so the arrowhead alone shows direction.
const double kLiftChevronMinZoom = 15;

/// Chevron depth along the line, in logical pixels.
const double kLiftChevronDepth = 4;

/// Chevron half-width across the line, in logical pixels (9 px total).
const double kLiftChevronHalfWidth = 4.5;

/// Dark chevron stroke width and the wider white casing under it.
const double kLiftChevronStrokeWidth = 1.6;
const double kLiftChevronCasingWidth = 3.6;

/// Chevron stroke and casing colours.
const Color kLiftChevronColor = LiftLine.coreColor;
const Color kLiftChevronCasingColor = LiftLine.casingColor;

/// Spacing between consecutive chevrons along the projected line, in
/// logical pixels. The gap centred on the midpoint is also one spacing,
/// which keeps the lift label slot clear.
const double kLiftChevronSpacing = 72;

/// No chevron within this many pixels of the bottom station.
const double kLiftChevronBottomInset = 24;

/// No chevron within this many pixels of the arrow tip (top station).
const double kLiftChevronTopInset = kLiftArrowLength + 14;

/// Chevrons whose centre is outside the viewport inflated by this many
/// pixels are culled.
const double kLiftChevronCullMargin = 16;

/// Whether chevrons are drawn at [zoom].
bool liftChevronsVisible(double zoom) => zoom >= kLiftChevronMinZoom;

// --- Helpers ---

/// The three vertices of an isosceles arrowhead: `[tip, left, right]`.
/// The base midpoint is [length] back from [tip] against [angle], and
/// the base is [base] wide. "Left"/"right" are relative to the
/// direction of travel in screen space (y down).
List<Offset> arrowheadVertices(
  Offset tip,
  double angle, {
  double length = kLiftArrowLength,
  double base = kLiftArrowBaseWidth,
}) {
  final dir = Offset(math.cos(angle), math.sin(angle));
  // Perpendicular pointing to the left of travel when y is down.
  final left = Offset(dir.dy, -dir.dx);
  final baseMid = tip - dir * length;
  return [tip, baseMid + left * (base / 2), baseMid - left * (base / 2)];
}

/// The three points of an open chevron centred on [centre] and pointing
/// along [angle]: `[leftArm, apex, rightArm]`, to be stroked as a
/// polyline. The apex is [depth]/2 ahead of [centre]; the arm ends are
/// [depth]/2 behind it, [halfWidth] to either side.
List<Offset> chevronVertices(
  Offset centre,
  double angle, {
  double depth = kLiftChevronDepth,
  double halfWidth = kLiftChevronHalfWidth,
}) {
  final dir = Offset(math.cos(angle), math.sin(angle));
  final left = Offset(dir.dy, -dir.dx);
  final apex = centre + dir * (depth / 2);
  final back = centre - dir * (depth / 2);
  return [back + left * halfWidth, apex, back - left * halfWidth];
}

const double _earthRadius = 6378137.0;
const double _degToRad = math.pi / 180;

/// Screen-space angle (see the convention above) of a lift's arrowhead,
/// from the point [backoffMeters] back along the polyline to the top
/// station ([points].last). Using a chord instead of the last segment
/// protects against short jogs at the top station. If the polyline is
/// shorter than [backoffMeters], the chord starts at the first point.
///
/// Computed in a local metre frame centred on the top station (x east,
/// y north, longitude scaled by cos(latitude)). That frame is the local
/// tangent of Web Mercator, so the angle equals the on-screen angle at
/// every zoom and needs computing only once per lift.
///
/// Returns null for fewer than two points or a zero-length polyline.
double? liftArrowBearing(
  List<LatLng> points, {
  double backoffMeters = kLiftArrowBackoffMeters,
}) {
  if (points.length < 2) return null;
  final top = points.last;
  final cosLat = math.cos(top.latitude * _degToRad);
  Offset xy(LatLng p) => Offset(
    (p.longitude - top.longitude) * _degToRad * _earthRadius * cosLat,
    (p.latitude - top.latitude) * _degToRad * _earthRadius,
  );

  var remaining = backoffMeters;
  var start = xy(points.first); // used if the polyline is too short
  for (var i = points.length - 1; i > 0; i--) {
    final b = xy(points[i]);
    final a = xy(points[i - 1]);
    final segment = (b - a).distance;
    if (segment >= remaining && segment > 0) {
      start = b + (a - b) * (remaining / segment);
      break;
    }
    remaining -= segment;
  }

  // The top station is the frame origin.
  final chord = Offset.zero - start;
  if (chord.distance == 0) return null;
  // Metre frame has y north; screen has y down.
  return math.atan2(-chord.dy, chord.dx);
}

/// One chevron on a projected lift line.
class ChevronPlacement {
  const ChevronPlacement({
    required this.centre,
    required this.angle,
    required this.distance,
  });

  /// Centre in screen pixels.
  final Offset centre;

  /// Screen-space angle of the local segment, pointing bottom → top.
  final double angle;

  /// Distance along the projected polyline from the bottom station, in
  /// pixels.
  final double distance;
}

/// Chevron positions along a lift projected to screen pixels
/// ([screenPts], bottom station first), in bottom → top order.
///
/// Positions sit at midpoint ± (spacing/2 + k·spacing) along the
/// polyline, so they are symmetric about the midpoint with a gap of one
/// [spacing] centred on it. Positions closer than [inset] to the bottom
/// or [arrowInset] to the top are dropped. If [viewport] is given,
/// chevrons whose centre is outside it inflated by [cullMargin] are
/// dropped too. Each angle is the direction of the segment the chevron
/// lies on.
List<ChevronPlacement> chevronPlacements(
  List<Offset> screenPts, {
  double spacing = kLiftChevronSpacing,
  double inset = kLiftChevronBottomInset,
  double arrowInset = kLiftChevronTopInset,
  Rect? viewport,
  double cullMargin = kLiftChevronCullMargin,
}) {
  assert(spacing > 0);
  if (screenPts.length < 2) return const [];

  // Cumulative length at each vertex.
  final cumulative = <double>[0];
  for (var i = 1; i < screenPts.length; i++) {
    cumulative.add(
      cumulative.last + (screenPts[i] - screenPts[i - 1]).distance,
    );
  }
  final total = cumulative.last;
  final lo = inset;
  final hi = total - arrowInset;
  if (total == 0 || hi < lo) return const [];

  final mid = total / 2;
  final distances = <double>[];
  for (var offset = spacing / 2; ; offset += spacing) {
    final below = mid - offset;
    final above = mid + offset;
    final belowOk = below >= lo;
    final aboveOk = above <= hi;
    if (!belowOk && !aboveOk) break;
    if (belowOk) distances.add(below);
    if (aboveOk) distances.add(above);
  }
  distances.sort();

  final cull = viewport?.inflate(cullMargin);
  final result = <ChevronPlacement>[];
  var seg = 0; // index of the segment start vertex
  for (final d in distances) {
    // Advance to the segment containing d, skipping zero-length ones.
    while (seg < screenPts.length - 2 &&
        (cumulative[seg + 1] < d || cumulative[seg + 1] == cumulative[seg])) {
      seg++;
    }
    final a = screenPts[seg];
    final b = screenPts[seg + 1];
    final length = cumulative[seg + 1] - cumulative[seg];
    if (length == 0) continue;
    final t = (d - cumulative[seg]) / length;
    final centre = a + (b - a) * t;
    if (cull != null && !cull.contains(centre)) continue;
    final dir = b - a;
    result.add(
      ChevronPlacement(
        centre: centre,
        angle: math.atan2(dir.dy, dir.dx),
        distance: d,
      ),
    );
  }
  return result;
}
