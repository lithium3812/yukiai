import 'package:material_ui/material_ui.dart';

import 'pistes.dart';

/// Compact, always-visible map key: piste difficulty colours plus the
/// lift symbol. Colours come from [kLegendDifficulties], the same table
/// the piste fills use.
class PisteLegend extends StatelessWidget {
  const PisteLegend({super.key});

  static const Color _background = Color(0xE6FFFFFF);
  static const TextStyle _labelStyle = TextStyle(
    fontSize: 11,
    color: Color(0xFF212121),
  );

  @override
  Widget build(BuildContext context) {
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
                symbol: _DifficultySwatch(style: style),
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
/// identifiable at low alpha.
class _DifficultySwatch extends StatelessWidget {
  const _DifficultySwatch({required this.style});

  final DifficultyStyle style;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: ValueKey('legend-${style.difficulties.first}'),
      decoration: BoxDecoration(
        color: style.fill,
        border: Border.all(color: style.base, width: 1.5),
      ),
    );
  }
}

/// Lift symbol: a dark line with a station dot at each end.
class _LiftSymbol extends StatelessWidget {
  const _LiftSymbol();

  @override
  Widget build(BuildContext context) {
    return const CustomPaint(painter: _LiftSymbolPainter());
  }
}

class _LiftSymbolPainter extends CustomPainter {
  const _LiftSymbolPainter();

  static const Color _color = Color(0xFF212121);
  static const double _dotRadius = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final start = Offset(_dotRadius, size.height - _dotRadius);
    final end = Offset(size.width - _dotRadius, _dotRadius);
    final line = Paint()
      ..color = _color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(start, end, line);
    final dot = Paint()..color = _color;
    canvas.drawCircle(start, _dotRadius, dot);
    canvas.drawCircle(end, _dotRadius, dot);
  }

  @override
  bool shouldRepaint(_LiftSymbolPainter oldDelegate) => false;
}
