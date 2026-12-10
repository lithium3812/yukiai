import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'hatch.dart';
import 'lift_direction.dart';
import 'map_style_tuning.dart';
import 'pistes.dart';

/// Compact, always-visible map key: piste difficulty colours plus the
/// lift symbol. Colours come from [kLegendDifficulties], the same table
/// the piste fills use; alphas and the hatch colour come from [tuning]
/// (the dev tuning panel's live values), defaulting to the constants.
class PisteLegend extends StatelessWidget {
  const PisteLegend({super.key, this.tuning});

  /// Live style overrides; null means [MapStyleTuning.defaults].
  final MapStyleTuning? tuning;

  static const Color _background = Color(0xE6FFFFFF);
  static const TextStyle _labelStyle = TextStyle(
    fontSize: 11,
    color: Color(0xFF212121),
  );

  @override
  Widget build(BuildContext context) {
    final tuning = this.tuning ?? MapStyleTuning.defaults;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final style in kLegendDifficulties)
              _LegendRow(
                symbol: _DifficultySwatch(
                  style: style,
                  fill: tuning.fillFor(style),
                  hatchColor: tuning.hatchColor,
                ),
                label: style.label,
              ),
            const _LegendRow(symbol: _LiftSymbol(), label: 'リフト'),
          ],
        ),
      ),
    );
  }
}

class _LegendRow extends StatelessWidget {
  const _LegendRow({required this.symbol, required this.label});

  final Widget symbol;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 14, height: 10, child: symbol),
          const SizedBox(width: 6),
          Text(label, style: PisteLegend._labelStyle),
        ],
      ),
    );
  }
}

/// The map's translucent fill (over the white card, as on the white
/// base map) with an opaque base-colour border so the hue stays
/// identifiable at low alpha. Hatched styles (advanced) also show the
/// map's diagonal hatch over the fill.
class _DifficultySwatch extends StatelessWidget {
  const _DifficultySwatch({
    required this.style,
    required this.fill,
    required this.hatchColor,
  });

  final DifficultyStyle style;
  final Color fill;
  final Color hatchColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: ValueKey('legend-${style.difficulties.first}'),
      decoration: BoxDecoration(
        color: fill,
        border: Border.all(color: style.base, width: 1.5),
      ),
      child: style.hatched
          ? CustomPaint(
              key: const ValueKey('legend-hatch'),
              painter: _HatchPainter(hatchColor),
              size: Size.infinite,
            )
          : null,
    );
  }
}

/// 45-degree hatch (bottom-left to top-right, as on the map) in the
/// map's hatch colour ([color], kHatchColor by default) and stroke width, clipped to the swatch.
class _HatchPainter extends CustomPainter {
  const _HatchPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = kHatchStrokeWidth;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    // Line x + y = c on a y-down canvas runs up-right at 45 degrees;
    // stepping c by spacing * sqrt(2) gives the perpendicular spacing.
    final step = kLegendHatchSpacingPx * math.sqrt2;
    for (var c = step / 2; c < size.width + size.height; c += step) {
      canvas.drawLine(
        Offset(c, 0),
        Offset(c - size.height, size.height),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HatchPainter oldDelegate) => oldDelegate.color != color;
}

/// Lift symbol, as on the map: a dark line with the boarding dot at the
/// bottom-left and the uphill arrowhead at the top-right.
class _LiftSymbol extends StatelessWidget {
  const _LiftSymbol();

  @override
  Widget build(BuildContext context) {
    return const CustomPaint(
      key: ValueKey('legend-lift'),
      painter: _LiftSymbolPainter(),
      size: Size.infinite,
    );
  }
}

/// Draws the lift symbol with the map's shared [arrowheadPath], scaled
/// down for the 14x10 legend box. No white casing: the swatch sits on
/// the white card, where a casing would be invisible.
class _LiftSymbolPainter extends CustomPainter {
  const _LiftSymbolPainter();

  static const Color _color = LiftLine.coreColor;
  static const double _dotRadius = 2.0;
  static const double _lineWidth = 1.5;
  static const double _arrowLength = 5.0;
  static const double _arrowBase = 4.5;

  /// Inset of the arrow tip from the top-right corner. Smaller than the
  /// dot radius, so the line between dot and arrowhead stays visible.
  static const double _tipInset = 1.0;

  @override
  void paint(Canvas canvas, Size size) {
    final start = Offset(_dotRadius, size.height - _dotRadius);
    final tip = Offset(size.width - _tipInset, _tipInset);
    final dir = tip - start;
    final angle = math.atan2(dir.dy, dir.dx);
    // Stop the line at the arrowhead's base so the butt end cannot poke
    // out past the triangle's sides.
    final lineEnd = tip - Offset.fromDirection(angle, _arrowLength);
    final fill = Paint()..color = _color;
    canvas.drawLine(
      start,
      lineEnd,
      Paint()
        ..color = _color
        ..strokeWidth = _lineWidth,
    );
    canvas.drawCircle(start, _dotRadius, fill);
    canvas.drawPath(
      arrowheadPath(tip, angle, length: _arrowLength, base: _arrowBase),
      fill,
    );
  }

  @override
  bool shouldRepaint(_LiftSymbolPainter oldDelegate) => false;
}
