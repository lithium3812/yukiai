import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yukiai/map_legend.dart';
import 'package:yukiai/pistes.dart';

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
      File('assets/madarao_pistes.geojson').readAsStringSync(),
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
}
