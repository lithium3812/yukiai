import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yukiai/lift_direction.dart';
import 'package:yukiai/map_legend.dart';
import 'package:yukiai/pistes.dart';
import 'package:yukiai/resorts.dart';

/// Records every draw call by name; keeps the arguments of the ones the
/// lift symbol is expected to make.
class _RecordingCanvas implements Canvas {
  final calls = <String>[];
  final lines = <(Offset, Offset, Paint)>[];
  final circles = <(Offset, double, Paint)>[];
  final paths = <(Path, Paint)>[];

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    calls.add('drawLine');
    lines.add((p1, p2, paint));
  }

  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    calls.add('drawCircle');
    circles.add((c, radius, paint));
  }

  @override
  void drawPath(Path path, Paint paint) {
    calls.add('drawPath');
    paths.add((path, paint));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add(invocation.memberName.toString());
    return null;
  }
}

Future<void> _pumpLegend(WidgetTester tester) =>
    tester.pumpWidget(const MaterialApp(home: Scaffold(body: PisteLegend())));

void main() {
  testWidgets('shows every difficulty label and the lift row', (tester) async {
    await _pumpLegend(tester);
    for (final label in ['初級', '中級', '上級', '最上級・非圧雪', 'リフト']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
  });

  testWidgets('swatch colours equal the map fill colours', (tester) async {
    await _pumpLegend(tester);
    for (final d in ['easy', 'intermediate', 'advanced', 'expert']) {
      final swatch = tester.widget<Container>(
        find.byKey(ValueKey('legend-$d')),
      );
      final decoration = swatch.decoration! as BoxDecoration;
      expect(
        decoration.color,
        PisteArea(difficulty: d, outers: const [], holes: const []).fillColor,
        reason: d,
      );
    }
  });

  testWidgets('advanced swatch is hatched, intermediate is not', (
    tester,
  ) async {
    await _pumpLegend(tester);
    Finder hatchIn(String d) => find.descendant(
      of: find.byKey(ValueKey('legend-$d')),
      matching: find.byType(CustomPaint),
    );
    expect(hatchIn('advanced'), findsOneWidget);
    expect(hatchIn('intermediate'), findsNothing);
    expect(
      tester.getSize(hatchIn('advanced')).isEmpty,
      isFalse,
      reason: 'hatch must fill the swatch',
    );
  });

  test('every difficulty in the bundled asset has a legend row', () {
    final raw = jsonDecode(
      File(kMadarao.pistesAsset!).readAsStringSync(),
    ) as Map<String, dynamic>;
    final difficulties = parseResortOverlay(raw).areas
        .map((a) => a.difficulty)
        .whereType<String>()
        .toSet();
    expect(difficulties, isNotEmpty);
    final covered = {
      for (final style in kLegendDifficulties) ...style.difficulties,
    };
    for (final d in difficulties) {
      expect(covered, contains(d), reason: d);
    }
  });

  testWidgets('lift symbol: dot bottom-left, shared arrowhead top-right', (
    tester,
  ) async {
    await _pumpLegend(tester);
    final finder = find.byKey(const ValueKey('legend-lift'));
    expect(finder, findsOneWidget);
    final render = tester.renderObject<RenderCustomPaint>(finder);
    final size = render.size;
    expect(size, const Size(14, 10), reason: 'legend symbol box');
    expect(render.painter, isNotNull);

    final canvas = _RecordingCanvas();
    render.painter!.paint(canvas, size);
    // One line, one station dot (bottom only), one arrowhead; nothing else.
    expect(canvas.calls, ['drawLine', 'drawCircle', 'drawPath']);

    final dark = LiftLine.coreColor.toARGB32();
    final (dotCentre, dotRadius, dotPaint) = canvas.circles.single;
    expect(dotCentre.dx, lessThan(size.width / 3), reason: 'dot on the left');
    expect(dotCentre.dy, greaterThan(size.height / 2), reason: 'dot low');
    expect(dotRadius, 2);
    expect(dotPaint.color.toARGB32(), dark);

    final (arrow, arrowPaint) = canvas.paths.single;
    expect(arrowPaint.style, PaintingStyle.fill);
    expect(arrowPaint.color.toARGB32(), dark);
    final bounds = arrow.getBounds();
    expect(bounds.center.dx, greaterThan(size.width / 2), reason: 'right');
    expect(bounds.center.dy, lessThan(size.height / 2), reason: 'top');
    expect(
      (Offset.zero & size).contains(bounds.topLeft) &&
          bounds.right <= size.width &&
          bounds.bottom <= size.height,
      isTrue,
      reason: 'arrowhead fits inside the symbol box',
    );

    // The line runs from the dot up and to the right, and stops at the
    // arrowhead's base.
    final (lineStart, lineEnd, linePaint) = canvas.lines.single;
    expect(linePaint.color.toARGB32(), dark);
    expect(lineStart, dotCentre, reason: 'line starts at the dot');
    final dir = lineEnd - lineStart;
    final angle = math.atan2(dir.dy, dir.dx);
    expect(angle, inExclusiveRange(-math.pi / 2, 0), reason: 'up-right');
    expect(dir.distance - dotRadius, greaterThan(3), reason: 'line visible');

    // The arrowhead is the map's shared helper at legend size (length 5,
    // base 4.5), tip first, pointing along the line.
    final metric = arrow.computeMetrics().single;
    expect(metric.isClosed, isTrue);
    final tip = metric.getTangentForOffset(0)!.position;
    final expected = arrowheadPath(tip, angle, length: 5, base: 4.5);
    _expectRectClose(bounds, expected.getBounds());
    expect(
      metric.length,
      closeTo(expected.computeMetrics().single.length, 1e-3),
    );
    final baseMid = tip - Offset.fromDirection(angle, 5);
    expect((baseMid - lineEnd).distance, closeTo(0, 1e-3));
  });
}

void _expectRectClose(Rect a, Rect b) {
  for (final (x, y) in [
    (a.left, b.left),
    (a.top, b.top),
    (a.right, b.right),
    (a.bottom, b.bottom),
  ]) {
    expect(x, closeTo(y, 1e-3));
  }
}
