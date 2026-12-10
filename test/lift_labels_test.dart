import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yukiai/lift_labels.dart';

LiftLabelCandidate _c(String label, double length, Rect rect) =>
    LiftLabelCandidate(label: label, length: length, rect: rect);

const Rect _screen = Rect.fromLTWH(0, 0, 400, 800);

void main() {
  group('selectLiftLabels', () {
    test('no two accepted rects intersect', () {
      final candidates = [
        for (var i = 0; i < 30; i++)
          _c(
            'L$i',
            100.0 + (i * 37) % 500,
            Rect.fromLTWH((i * 23) % 200.0, (i * 11) % 120.0, 50, 16),
          ),
      ];
      final accepted = selectLiftLabels(candidates, _screen);
      expect(accepted, isNotEmpty);
      expect(accepted.length, lessThan(candidates.length));
      for (var i = 0; i < accepted.length; i++) {
        for (var j = i + 1; j < accepted.length; j++) {
          expect(
            accepted[i].rect.overlaps(accepted[j].rect),
            isFalse,
            reason: '${accepted[i].label} vs ${accepted[j].label}',
          );
        }
      }
    });

    test('when two collide the longer lift wins', () {
      final short = _c('Short', 400, const Rect.fromLTWH(100, 100, 60, 16));
      final long = _c('Long', 900, const Rect.fromLTWH(120, 105, 60, 16));
      expect(selectLiftLabels([short, long], _screen).map((c) => c.label), [
        'Long',
      ]);
      expect(selectLiftLabels([long, short], _screen).map((c) => c.label), [
        'Long',
      ]);
    });

    test('ties resolve deterministically by name', () {
      final b = _c('No.3', 500, const Rect.fromLTWH(100, 100, 60, 16));
      final a = _c('No.1', 500, const Rect.fromLTWH(110, 100, 60, 16));
      expect(selectLiftLabels([b, a], _screen).single.label, 'No.1');
      expect(selectLiftLabels([a, b], _screen).single.label, 'No.1');
    });

    test('off-screen rects are dropped', () {
      final candidates = [
        _c('Inside', 100, const Rect.fromLTWH(10, 10, 60, 16)),
        _c('Left', 900, const Rect.fromLTWH(-80, 10, 60, 16)),
        _c('Below', 900, const Rect.fromLTWH(10, 900, 60, 16)),
        _c('Straddling', 900, const Rect.fromLTWH(370, 300, 60, 16)),
      ];
      expect(selectLiftLabels(candidates, _screen).map((c) => c.label), [
        'Inside',
      ]);
    });

    test('non-overlapping labels are all kept', () {
      final candidates = [
        _c('A', 100, const Rect.fromLTWH(10, 10, 60, 16)),
        _c('B', 200, const Rect.fromLTWH(10, 40, 60, 16)),
      ];
      expect(selectLiftLabels(candidates, _screen), hasLength(2));
    });
  });

  test('labels are zoom-gated at 14', () {
    expect(liftLabelsVisible(13.9), isFalse);
    expect(liftLabelsVisible(14), isTrue);
  });

  testWidgets('LiftLabel draws the text twice: halo under #212121 fill', (
    tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: LiftLabel('No.2')),
      ),
    );
    final texts = tester.widgetList<Text>(find.text('No.2')).toList();
    expect(texts, hasLength(2));
    final halo = texts.first.style!;
    final fill = texts.last.style!;
    expect(halo.foreground!.style, PaintingStyle.stroke);
    expect(halo.foreground!.strokeWidth, 3);
    expect(halo.foreground!.color, const Color(0xFFFFFFFF));
    expect(fill.color, const Color(0xFF212121));
    expect(fill.fontSize, 11);
    expect(fill.fontWeight, FontWeight.w600);
    expect(texts.every((t) => t.maxLines == 1), isTrue);
  });
}
