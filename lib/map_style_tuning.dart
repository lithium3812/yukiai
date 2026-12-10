import 'package:material_ui/material_ui.dart';

import 'hatch.dart';
import 'lift_labels.dart';
import 'pistes.dart';
import 'terrain_tiles.dart';

// Dev-only map style tuning panel (approved 2026-12-10). Lets style
// values be adjusted live on a device in a special build
// (--dart-define=DEV_PANEL=true, Codemagic workflow
// ios-testflight-tuning), so the chosen numbers can be read off and baked
// in as defaults without a full build per tweak. Normal builds never show
// the panel.

/// Whether this build shows the dev style tuning panel. False unless the
/// app was built with `--dart-define=DEV_PANEL=true`.
const bool kDevPanel = bool.fromEnvironment('DEV_PANEL');

/// Inclusive slider range for one tunable value, with its step.
class TuningRange {
  const TuningRange(this.min, this.max, this.step);

  final double min;
  final double max;
  final double step;

  int get divisions => ((max - min) / step).round();
}

const TuningRange kPisteAlphaRange = TuningRange(0.05, 0.40, 0.01);
const TuningRange kHatchSpacingRange = TuningRange(10, 80, 1);
const TuningRange kHatchAlphaRange = TuningRange(0.10, 0.80, 0.01);
const TuningRange kHillshadeOpacityRange = TuningRange(0.0, 0.80, 0.01);
const TuningRange kLiftLabelFontSizeRange = TuningRange(9, 15, 0.5);

/// Live style values for the map and legend. [defaults] is built from
/// the existing constants, so an untouched tuning draws exactly what the
/// constants draw.
@immutable
class MapStyleTuning {
  const MapStyleTuning({
    required this.pisteAlphas,
    required this.hatchSpacingMeters,
    required this.hatchAlpha,
    required this.hillshadeOpacity,
    required this.liftLabelFontSize,
  });

  /// Values from [kLegendDifficulties], lib/hatch.dart,
  /// [kHillshadeOpacity] and [kLiftLabelFontSize].
  static final MapStyleTuning defaults = MapStyleTuning(
    pisteAlphas: {
      for (final style in kLegendDifficulties)
        style.difficulties.first: style.alpha,
    },
    hatchSpacingMeters: kHatchSpacingMeters,
    hatchAlpha: kHatchAlpha,
    hillshadeOpacity: kHillshadeOpacity,
    liftLabelFontSize: kLiftLabelFontSize,
  );

  /// Fill alpha per legend row, keyed by the row's primary difficulty
  /// (`DifficultyStyle.difficulties.first`).
  final Map<String, double> pisteAlphas;
  final double hatchSpacingMeters;
  final double hatchAlpha;
  final double hillshadeOpacity;
  final double liftLabelFontSize;

  /// Fill alpha for [style] (its constant alpha if not tuned).
  double alphaFor(DifficultyStyle style) =>
      pisteAlphas[style.difficulties.first] ?? style.alpha;

  /// Translucent fill colour for [style].
  Color fillFor(DifficultyStyle style) =>
      style.base.withValues(alpha: alphaFor(style));

  /// Fill colour for [area]; areas without a legend row keep
  /// [PisteArea.fillColor].
  Color areaFill(PisteArea area) {
    final style = difficultyStyleFor(area.difficulty);
    return style == null ? area.fillColor : fillFor(style);
  }

  /// Hatch line colour as drawn on the map and in the legend.
  Color get hatchColor => kHatchBaseColor.withValues(alpha: hatchAlpha);

  MapStyleTuning copyWith({
    Map<String, double>? pisteAlphas,
    double? hatchSpacingMeters,
    double? hatchAlpha,
    double? hillshadeOpacity,
    double? liftLabelFontSize,
  }) => MapStyleTuning(
    pisteAlphas: pisteAlphas ?? this.pisteAlphas,
    hatchSpacingMeters: hatchSpacingMeters ?? this.hatchSpacingMeters,
    hatchAlpha: hatchAlpha ?? this.hatchAlpha,
    hillshadeOpacity: hillshadeOpacity ?? this.hillshadeOpacity,
    liftLabelFontSize: liftLabelFontSize ?? this.liftLabelFontSize,
  );

  /// Copy with the fill alpha of the row keyed [difficulty] set to [alpha].
  MapStyleTuning withPisteAlpha(String difficulty, double alpha) =>
      copyWith(pisteAlphas: {...pisteAlphas, difficulty: alpha});

  /// Plain-text readout of every value, one `key: value` per line, named
  /// after the constants they override, for copying back to the code.
  String get readout {
    String f2(double v) => v.toStringAsFixed(2);
    return [
      for (final style in kLegendDifficulties)
        '${style.difficulties.first}_alpha: ${f2(alphaFor(style))}',
      'hatch_spacing_m: ${hatchSpacingMeters.toStringAsFixed(0)}',
      'hatch_alpha: ${f2(hatchAlpha)}',
      'hillshade_opacity: ${f2(hillshadeOpacity)}',
      'lift_label_font_size: ${liftLabelFontSize.toStringAsFixed(1)}',
    ].join('\n');
  }
}

/// Content of the dev tuning bottom sheet: one slider per value, the
/// selectable readout and a reset button. Stateless; the map page owns
/// the value and rebuilds the sheet through [onChanged].
class MapStyleTuningPanel extends StatelessWidget {
  const MapStyleTuningPanel({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final MapStyleTuning value;
  final ValueChanged<MapStyleTuning> onChanged;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Map style tuning (dev)',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final style in kLegendDifficulties)
              _TuningSlider(
                key: ValueKey('tuning-${style.difficulties.first}-alpha'),
                label: '${style.label} alpha',
                value: value.alphaFor(style),
                range: kPisteAlphaRange,
                format: (v) => v.toStringAsFixed(2),
                onChanged: (v) => onChanged(
                  value.withPisteAlpha(style.difficulties.first, v),
                ),
              ),
            _TuningSlider(
              key: const ValueKey('tuning-hatch-spacing'),
              label: 'Hatch spacing (m)',
              value: value.hatchSpacingMeters,
              range: kHatchSpacingRange,
              format: (v) => v.toStringAsFixed(0),
              onChanged: (v) =>
                  onChanged(value.copyWith(hatchSpacingMeters: v)),
            ),
            _TuningSlider(
              key: const ValueKey('tuning-hatch-alpha'),
              label: 'Hatch alpha',
              value: value.hatchAlpha,
              range: kHatchAlphaRange,
              format: (v) => v.toStringAsFixed(2),
              onChanged: (v) => onChanged(value.copyWith(hatchAlpha: v)),
            ),
            _TuningSlider(
              key: const ValueKey('tuning-hillshade-opacity'),
              label: 'Hillshade opacity',
              value: value.hillshadeOpacity,
              range: kHillshadeOpacityRange,
              format: (v) => v.toStringAsFixed(2),
              onChanged: (v) => onChanged(value.copyWith(hillshadeOpacity: v)),
            ),
            _TuningSlider(
              key: const ValueKey('tuning-lift-label-font-size'),
              label: 'Lift label size',
              value: value.liftLabelFontSize,
              range: kLiftLabelFontSizeRange,
              format: (v) => v.toStringAsFixed(1),
              onChanged: (v) => onChanged(value.copyWith(liftLabelFontSize: v)),
            ),
            const Divider(),
            SelectableText(
              value.readout,
              key: const ValueKey('tuning-readout'),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const ValueKey('tuning-reset'),
                onPressed: () => onChanged(MapStyleTuning.defaults),
                icon: const Icon(Icons.restart_alt),
                label: const Text('Reset to defaults'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TuningSlider extends StatelessWidget {
  const _TuningSlider({
    super.key,
    required this.label,
    required this.value,
    required this.range,
    required this.format,
    required this.onChanged,
  });

  final String label;
  final double value;
  final TuningRange range;
  final String Function(double) format;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 130, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(range.min, range.max),
            min: range.min,
            max: range.max,
            divisions: range.divisions,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(format(value), textAlign: TextAlign.end),
        ),
      ],
    );
  }
}
