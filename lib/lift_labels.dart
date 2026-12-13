import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'pistes.dart';

/// Lift labels are shown from this zoom up. At z13 lifts are only
/// 28–61 px long and labels would bury the lines.
const double kLiftLabelMinZoom = 14;

/// Default lift label font size in logical pixels.
const double kLiftLabelFontSize = 11;

/// Padding around the measured text when testing labels for overlap.
const double kLiftLabelPadding = 3;

/// Whether lift labels are shown at [zoom].
bool liftLabelsVisible(double zoom) => zoom >= kLiftLabelMinZoom;

/// One label to place: the lift's [label], its [length] in metres
/// (longer lifts win collisions) and its padded screen [rect].
class LiftLabelCandidate {
  const LiftLabelCandidate({
    required this.label,
    required this.length,
    required this.rect,
  });

  final String label;
  final double length;
  final Rect rect;
}

/// Greedy, deterministic label placement. Candidates are taken longest
/// lift first, then by label; a candidate is accepted only if its rect
/// lies fully inside [viewport], does not intersect any [blocked] rect
/// and does not intersect a rect accepted before it. Returns the
/// accepted candidates in acceptance order.
///
/// Also used for course-name labels (lib/course_labels.dart), with the
/// accepted lift label rects as [blocked] so lift labels always win.
List<LiftLabelCandidate> selectLiftLabels(
  List<LiftLabelCandidate> candidates,
  Rect viewport, {
  List<Rect> blocked = const [],
}) {
  final sorted = [...candidates]
    ..sort((a, b) {
      final byLength = b.length.compareTo(a.length);
      return byLength != 0 ? byLength : a.label.compareTo(b.label);
    });
  final accepted = <LiftLabelCandidate>[];
  for (final candidate in sorted) {
    final rect = candidate.rect;
    final onScreen =
        rect.left >= viewport.left &&
        rect.top >= viewport.top &&
        rect.right <= viewport.right &&
        rect.bottom <= viewport.bottom;
    if (!onScreen) continue;
    if (blocked.any((b) => b.overlaps(rect))) continue;
    if (accepted.any((a) => a.rect.overlaps(rect))) continue;
    accepted.add(candidate);
  }
  return accepted;
}

/// One lift label: dark text with a white halo (the same text drawn
/// twice, a white stroke underneath and the fill on top), single line.
///
/// Course-name labels (lib/course_labels.dart) reuse it with their own
/// [color], [fontSize] and [fontWeight].
class LiftLabel extends StatelessWidget {
  const LiftLabel(
    this.label, {
    super.key,
    this.fontSize = kLiftLabelFontSize,
    this.color = fillColor,
    this.fontWeight = FontWeight.w600,
  });

  final String label;

  /// Font size; [kLiftLabelFontSize] unless the dev tuning panel
  /// overrides it.
  final double fontSize;

  /// Text fill colour, drawn over the white halo.
  final Color color;

  final FontWeight fontWeight;

  static const Color fillColor = Color(0xFF212121);
  static const Color haloColor = Color(0xFFFFFFFF);
  static const double haloWidth = 3;

  static const TextStyle textStyle = TextStyle(
    fontSize: kLiftLabelFontSize,
    fontWeight: FontWeight.w600,
  );

  @override
  Widget build(BuildContext context) {
    final style = textStyle.copyWith(
      fontSize: fontSize,
      fontWeight: fontWeight,
    );
    return Stack(
      children: [
        Text(
          label,
          maxLines: 1,
          softWrap: false,
          style: style.copyWith(
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = haloWidth
              ..strokeJoin = StrokeJoin.round
              ..color = haloColor,
          ),
        ),
        Text(
          label,
          maxLines: 1,
          softWrap: false,
          style: style.copyWith(color: color),
        ),
      ],
    );
  }
}

/// A label to place, independent of the camera: its text, its length
/// in metres (longer wins collisions), the map point it is centred on
/// and an optional [tag] (e.g. the course it labels) that travels with
/// it through placement, so per-label data never has to be looked up by
/// the label text (which need not be unique).
class LabelSource {
  const LabelSource(this.label, this.length, this.point, {this.tag});

  final String label;
  final double length;
  final LatLng point;
  final Object? tag;
}

/// An accepted label: its screen-space candidate and the source it was
/// placed from (map anchor and tag).
typedef PlacedLabel = ({LiftLabelCandidate candidate, LabelSource source});

// Text sizes never change for a given label, style and text scale.
final Map<(String, TextStyle, TextScaler), Size> _labelSizes = {};

Size _measureLabel(String label, TextStyle style, TextScaler scaler) =>
    _labelSizes[(label, style, scaler)] ??= () {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        maxLines: 1,
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout();
      final size = painter.size;
      painter.dispose();
      return size;
    }();

/// Projects [sources] onto the screen with [camera], measures each label
/// in [style] (padded by [kLiftLabelPadding]) and keeps the ones
/// [selectLiftLabels] accepts against [blocked].
List<PlacedLabel> placeLabels({
  required MapCamera camera,
  required List<LabelSource> sources,
  required TextStyle style,
  required TextScaler textScaler,
  List<Rect> blocked = const [],
}) {
  // Keyed by candidate identity, so duplicate names cannot collide.
  final placedFrom = Map<LiftLabelCandidate, LabelSource>.identity();
  final candidates = <LiftLabelCandidate>[];
  for (final source in sources) {
    final size = _measureLabel(source.label, style, textScaler);
    final candidate = LiftLabelCandidate(
      label: source.label,
      length: source.length,
      rect: Rect.fromCenter(
        center: camera.latLngToScreenOffset(source.point),
        width: size.width + 2 * kLiftLabelPadding,
        height: size.height + 2 * kLiftLabelPadding,
      ),
    );
    placedFrom[candidate] = source;
    candidates.add(candidate);
  }
  final viewport = Offset.zero & camera.nonRotatedSize;
  return [
    for (final candidate in selectLiftLabels(
      candidates,
      viewport,
      blocked: blocked,
    ))
      (candidate: candidate, source: placedFrom[candidate]!),
  ];
}

// Midpoints and lengths are computed once per lift list.
final Expando<List<LabelSource>> _liftSources = Expando();

/// The lift labels [LiftLabelLayer] shows for [camera]: none below
/// [kLiftLabelMinZoom]. Course labels use the result to keep clear of
/// lift labels.
List<PlacedLabel> placeLiftLabels(
  MapCamera camera,
  List<LiftLine> lifts, {
  required double fontSize,
  required TextScaler textScaler,
}) {
  if (!liftLabelsVisible(camera.zoom)) return const [];
  return placeLabels(
    camera: camera,
    sources: _liftSources[lifts] ??= [
      for (final lift in lifts)
        if (lift.label case final label?)
          LabelSource(label, lift.length, lift.midpoint),
    ],
    style: LiftLabel.textStyle.copyWith(fontSize: fontSize),
    textScaler: textScaler,
  );
}

/// Placed labels as an upright, pointer-transparent [MarkerLayer].
Widget labelMarkerLayer(
  List<PlacedLabel> placed,
  Widget Function(PlacedLabel placed) builder,
) => IgnorePointer(
  child: MarkerLayer(
    // Labels stay upright on screen, matching the screen-space rects.
    rotate: true,
    markers: [
      for (final label in placed)
        Marker(
          point: label.source.point,
          width: label.candidate.rect.width,
          height: label.candidate.rect.height,
          child: Center(child: builder(label)),
        ),
    ],
  ),
);

/// Lift labels for the map: placed in `FlutterMap.children` above the
/// lift lines and station dots and below the member pins. Rebuilds on
/// every camera change (via [MapCamera.of]), hides below
/// [kLiftLabelMinZoom], and drops labels that would overlap a longer
/// lift's label or leave the screen. Wrapped in [IgnorePointer] so
/// labels never block long-press or pin taps.
class LiftLabelLayer extends StatelessWidget {
  const LiftLabelLayer({
    super.key,
    required this.lifts,
    this.fontSize = kLiftLabelFontSize,
  });

  final List<LiftLine> lifts;

  /// Label font size (overridable from the dev tuning panel).
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final placed = placeLiftLabels(
      MapCamera.of(context),
      lifts,
      fontSize: fontSize,
      textScaler: MediaQuery.textScalerOf(context),
    );
    if (placed.isEmpty) return const SizedBox.shrink();
    return labelMarkerLayer(
      placed,
      (placed) => LiftLabel(placed.candidate.label, fontSize: fontSize),
    );
  }
}
