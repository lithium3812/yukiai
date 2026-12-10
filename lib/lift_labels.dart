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
/// lies fully inside [viewport] and does not intersect a rect accepted
/// before it. Returns the accepted candidates in acceptance order.
List<LiftLabelCandidate> selectLiftLabels(
  List<LiftLabelCandidate> candidates,
  Rect viewport,
) {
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
    if (accepted.any((a) => a.rect.overlaps(rect))) continue;
    accepted.add(candidate);
  }
  return accepted;
}

/// One lift label: dark text with a white halo (the same text drawn
/// twice, a white stroke underneath and the fill on top), single line.
class LiftLabel extends StatelessWidget {
  const LiftLabel(this.label, {super.key, this.fontSize = kLiftLabelFontSize});

  final String label;

  /// Font size; [kLiftLabelFontSize] unless the dev tuning panel
  /// overrides it.
  final double fontSize;

  static const Color fillColor = Color(0xFF212121);
  static const Color haloColor = Color(0xFFFFFFFF);
  static const double haloWidth = 3;

  static const TextStyle textStyle = TextStyle(
    fontSize: kLiftLabelFontSize,
    fontWeight: FontWeight.w600,
  );

  @override
  Widget build(BuildContext context) {
    final style = textStyle.copyWith(fontSize: fontSize);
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
          style: style.copyWith(color: fillColor),
        ),
      ],
    );
  }
}

/// Per-lift data that does not depend on the camera.
class _LabelSource {
  const _LabelSource(this.label, this.length, this.midpoint);

  final String label;
  final double length;
  final LatLng midpoint;
}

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

  // Midpoints and lengths are computed once per lift list.
  static final Expando<List<_LabelSource>> _sources = Expando();

  // Text sizes never change for a given label, font size and text scale.
  static final Map<(String, double, TextScaler), Size> _sizes = {};

  static List<_LabelSource> _sourcesFor(List<LiftLine> lifts) =>
      _sources[lifts] ??= [
        for (final lift in lifts)
          if (lift.label case final label?)
            _LabelSource(label, lift.length, lift.midpoint),
      ];

  static Size _measure(String label, double fontSize, TextScaler scaler) =>
      _sizes[(label, fontSize, scaler)] ??= () {
        final painter = TextPainter(
          text: TextSpan(
            text: label,
            style: LiftLabel.textStyle.copyWith(fontSize: fontSize),
          ),
          maxLines: 1,
          textDirection: TextDirection.ltr,
          textScaler: scaler,
        )..layout();
        final size = painter.size;
        painter.dispose();
        return size;
      }();

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    if (!liftLabelsVisible(camera.zoom)) return const SizedBox.shrink();
    final scaler = MediaQuery.textScalerOf(context);
    final sources = _sourcesFor(lifts);
    // Keyed by candidate identity, so duplicate names cannot collide.
    final midpoints = Map<LiftLabelCandidate, LatLng>.identity();
    final candidates = <LiftLabelCandidate>[];
    for (final source in sources) {
      final size = _measure(source.label, fontSize, scaler);
      final candidate = LiftLabelCandidate(
        label: source.label,
        length: source.length,
        rect: Rect.fromCenter(
          center: camera.latLngToScreenOffset(source.midpoint),
          width: size.width + 2 * kLiftLabelPadding,
          height: size.height + 2 * kLiftLabelPadding,
        ),
      );
      midpoints[candidate] = source.midpoint;
      candidates.add(candidate);
    }
    final viewport = Offset.zero & camera.nonRotatedSize;
    final accepted = selectLiftLabels(candidates, viewport);
    return IgnorePointer(
      child: MarkerLayer(
        // Labels stay upright on screen, matching the screen-space rects.
        rotate: true,
        markers: [
          for (final candidate in accepted)
            Marker(
              point: midpoints[candidate]!,
              width: candidate.rect.width,
              height: candidate.rect.height,
              child: Center(
                child: LiftLabel(candidate.label, fontSize: fontSize),
              ),
            ),
        ],
      ),
    );
  }
}
