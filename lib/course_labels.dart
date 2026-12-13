import 'package:flutter_map/flutter_map.dart';
import 'package:material_ui/material_ui.dart';

import 'lift_labels.dart';
import 'pistes.dart';

/// Course-name labels are shown from this zoom up, one step stricter
/// than lift labels ([kLiftLabelMinZoom] 14): Madarao has 50 and Shiga
/// Kogen 63 named courses, which would bury the map at z14.
const double kCourseLabelMinZoom = 15;

/// Course label font size in logical pixels: one step below lift labels
/// ([kLiftLabelFontSize] 11), so lifts read as the primary landmarks.
const double kCourseLabelFontSize = 10;

/// Course label weight: lighter than lift labels (w600).
const FontWeight kCourseLabelFontWeight = FontWeight.w500;

/// Whether course-name labels are shown at [zoom].
bool courseLabelsVisible(double zoom) => zoom >= kCourseLabelMinZoom;

/// Text colour of a course label: a darker shade of its difficulty's
/// legend hue (the legend's own greens and reds are too light for text
/// on a white halo), the legend colour where it is already dark, grey
/// for untagged or unknown difficulties.
Color courseLabelColor(String? difficulty) => switch (difficulty) {
  'easy' => const Color(0xFF2E7D32),
  'intermediate' => const Color(0xFFC62828),
  'advanced' => const Color(0xFF212121),
  'expert' || 'freeride' => const Color(0xFF6A1B9A),
  _ => const Color(0xFF616161),
};

/// Course labels to show for [camera]: none below [kCourseLabelMinZoom];
/// otherwise greedy, longest course first, never overlapping each other
/// or any rect in [liftLabelRects] (lift labels win), and fully on
/// screen.
List<PlacedLabel> placeCourseLabels(
  MapCamera camera,
  List<CourseLabel> courses, {
  required TextScaler textScaler,
  List<Rect> liftLabelRects = const [],
}) {
  if (!courseLabelsVisible(camera.zoom)) return const [];
  return placeLabels(
    camera: camera,
    sources: _sources[courses] ??= [
      for (final course in courses)
        LabelSource(course.name, course.length, course.point, tag: course),
    ],
    style: LiftLabel.textStyle.copyWith(
      fontSize: kCourseLabelFontSize,
      fontWeight: kCourseLabelFontWeight,
    ),
    textScaler: textScaler,
    blocked: liftLabelRects,
  );
}

final Expando<List<LabelSource>> _sources = Expando();

/// Course-name labels for the map: in `FlutterMap.children` above the
/// piste fills and lift symbols and below the member pins, next to
/// [LiftLabelLayer]. Rebuilds on every camera change. To let lift labels
/// win, it places the lift labels exactly as [LiftLabelLayer] does
/// ([placeLiftLabels] with the same [lifts] and [liftFontSize]) and
/// keeps clear of their rects. Wrapped in [IgnorePointer], so long-press
/// for the meeting pin works on labels too.
class CourseLabelLayer extends StatelessWidget {
  const CourseLabelLayer({
    super.key,
    required this.courses,
    required this.lifts,
    this.liftFontSize = kLiftLabelFontSize,
  });

  final List<CourseLabel> courses;
  final List<LiftLine> lifts;

  /// Must match the [LiftLabelLayer.fontSize] in use.
  final double liftFontSize;

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    if (courses.isEmpty || !courseLabelsVisible(camera.zoom)) {
      return const SizedBox.shrink();
    }
    final scaler = MediaQuery.textScalerOf(context);
    final liftRects = [
      for (final placed in placeLiftLabels(
        camera,
        lifts,
        fontSize: liftFontSize,
        textScaler: scaler,
      ))
        placed.candidate.rect,
    ];
    final placed = placeCourseLabels(
      camera,
      courses,
      textScaler: scaler,
      liftLabelRects: liftRects,
    );
    if (placed.isEmpty) return const SizedBox.shrink();
    return labelMarkerLayer(
      placed,
      // Difficulty travels with each placed label: course names need not
      // be unique (e.g. the same name in two areas of a cluster).
      (label) => LiftLabel(
        label.candidate.label,
        fontSize: kCourseLabelFontSize,
        fontWeight: kCourseLabelFontWeight,
        color: courseLabelColor((label.source.tag as CourseLabel).difficulty),
      ),
    );
  }
}
