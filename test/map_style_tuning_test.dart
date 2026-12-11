import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yukiai/api.dart';
import 'package:yukiai/hatch.dart';
import 'package:yukiai/lift_labels.dart';
import 'package:yukiai/map_legend.dart';
import 'package:yukiai/map_page.dart';
import 'package:yukiai/map_style_tuning.dart';
import 'package:yukiai/models.dart';
import 'package:yukiai/pistes.dart';
import 'package:yukiai/resorts.dart';
import 'package:yukiai/session_store.dart';
import 'package:yukiai/terrain_tiles.dart';

/// Never reaches Supabase: every refresh fails like an offline phone.
class _OfflineApi extends MeetupApi {
  @override
  Future<GroupState> getState(String memberToken) async =>
      throw const ApiException('network');
}

const _geolocatorChannel = MethodChannel('flutter.baseflow.com/geolocator');

Future<void> _pumpMapPage(WidgetTester tester, {bool? devPanel}) async {
  // Location permission "denied forever" (index 1): the page shows its
  // notice and never starts the position stream.
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    _geolocatorChannel,
    (call) async => call.method == 'checkPermission' ? 1 : null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _geolocatorChannel,
      null,
    ),
  );
  final session = Session(
    name: 'テスト',
    groupId: 'g',
    groupToken: 'ABC123',
    memberId: 'm',
    memberToken: 't',
    expiresAt: DateTime.now().add(const Duration(hours: 8)),
  );
  final page = devPanel == null
      ? GroupMapPage(
          session: session,
          resort: kMadarao,
          api: _OfflineApi(),
          store: SessionStore(),
          onSessionEnded: () {},
        )
      : GroupMapPage(
          session: session,
          resort: kMadarao,
          api: _OfflineApi(),
          store: SessionStore(),
          onSessionEnded: () {},
          devPanelEnabled: devPanel,
        );
  await tester.pumpWidget(MaterialApp(home: page));
  await tester.pump();
}

/// Unmounts the page so its 20 s refresh timer is cancelled.
Future<void> _unmount(WidgetTester tester) =>
    tester.pumpWidget(const SizedBox.shrink());

final _tuningButton = find.byKey(const ValueKey('dev-tuning-button'));
final _readout = find.byKey(const ValueKey('tuning-readout'));

String _readoutText(WidgetTester tester) =>
    tester.widget<SelectableText>(_readout).data!;

void main() {
  test('kDevPanel is off unless built with DEV_PANEL=true', () {
    expect(kDevPanel, isFalse);
  });

  test('defaults equal the existing style constants', () {
    final t = MapStyleTuning.defaults;
    for (final style in kLegendDifficulties) {
      expect(t.alphaFor(style), style.alpha, reason: style.label);
      expect(t.fillFor(style), style.fill, reason: style.label);
    }
    for (final d in [
      'easy',
      'intermediate',
      'advanced',
      'expert',
      'freeride',
      null,
      'unknown',
    ]) {
      final area = PisteArea(difficulty: d, outers: const [], holes: const []);
      expect(t.areaFill(area), area.fillColor, reason: '$d');
    }
    expect(t.hatchSpacingMeters, kHatchSpacingMeters);
    expect(t.hatchColor, kHatchColor);
    expect(t.hillshadeOpacity, kHillshadeOpacity);
    expect(t.liftLabelFontSize, kLiftLabelFontSize);
    expect(LiftLabel.textStyle.fontSize, kLiftLabelFontSize);
  });

  test('readout lists every value with its default', () {
    expect(
      MapStyleTuning.defaults.readout,
      'easy_alpha: 0.40\n'
      'intermediate_alpha: 0.40\n'
      'advanced_alpha: 0.18\n'
      'expert_alpha: 0.20\n'
      'hatch_spacing_m: 30\n'
      'hatch_alpha: 0.80\n'
      'hillshade_opacity: 0.23\n'
      'lift_label_font_size: 11.0',
    );
  });

  testWidgets('legend swatches follow overridden alphas and hatch alpha', (
    tester,
  ) async {
    final tuning = MapStyleTuning.defaults
        .withPisteAlpha('advanced', 0.30)
        .copyWith(hatchAlpha: 0.70);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PisteLegend(tuning: tuning)),
      ),
    );
    final swatch = tester.widget<Container>(
      find.byKey(const ValueKey('legend-advanced')),
    );
    expect(
      (swatch.decoration! as BoxDecoration).color,
      const Color(0xFF212121).withValues(alpha: 0.30),
    );
    final hatch = tester.widget<CustomPaint>(
      find.byKey(const ValueKey('legend-hatch')),
    );
    // The painter class is private; read its public colour dynamically.
    expect(
      (hatch.painter as dynamic).color,
      kHatchBaseColor.withValues(alpha: 0.70),
    );
    final easy = tester.widget<Container>(
      find.byKey(const ValueKey('legend-easy')),
    );
    expect(
      (easy.decoration! as BoxDecoration).color,
      kLegendDifficulties.first.fill,
      reason: 'untouched rows keep their default fill',
    );
  });

  testWidgets('no tuning button on the map page by default', (tester) async {
    await _pumpMapPage(tester);
    expect(find.text('合流マップ'), findsOneWidget);
    expect(_tuningButton, findsNothing);
    expect(find.byIcon(Icons.tune), findsNothing);
    await _unmount(tester);
  });

  testWidgets('enabled: button opens a sheet with all sliders and readout', (
    tester,
  ) async {
    await _pumpMapPage(tester, devPanel: true);
    expect(_tuningButton, findsOneWidget);
    await tester.tap(_tuningButton);
    await tester.pumpAndSettle();
    for (final key in [
      'tuning-easy-alpha',
      'tuning-intermediate-alpha',
      'tuning-advanced-alpha',
      'tuning-expert-alpha',
      'tuning-hatch-spacing',
      'tuning-hatch-alpha',
      'tuning-hillshade-opacity',
      'tuning-lift-label-font-size',
    ]) {
      final row = find.byKey(ValueKey(key));
      expect(row, findsOneWidget, reason: key);
      expect(
        find.descendant(of: row, matching: find.byType(Slider)),
        findsOneWidget,
        reason: key,
      );
    }
    expect(_readout, findsOneWidget);
    expect(_readoutText(tester), MapStyleTuning.defaults.readout);
    expect(find.byKey(const ValueKey('tuning-reset')), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('moving the advanced-alpha slider updates the readout; '
      'reset restores defaults', (tester) async {
    await _pumpMapPage(tester, devPanel: true);
    await tester.tap(_tuningButton);
    await tester.pumpAndSettle();
    expect(_readoutText(tester), contains('advanced_alpha: 0.18'));

    final slider = find.descendant(
      of: find.byKey(const ValueKey('tuning-advanced-alpha')),
      matching: find.byType(Slider),
    );
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    await tester.drag(slider, const Offset(200, 0));
    await tester.pumpAndSettle();

    final text = _readoutText(tester);
    expect(text, isNot(contains('advanced_alpha: 0.18')));
    final advanced = double.parse(
      RegExp(r'advanced_alpha: ([0-9.]+)').firstMatch(text)!.group(1)!,
    );
    expect(advanced, greaterThan(0.18));
    expect(advanced, lessThanOrEqualTo(kPisteAlphaRange.max));
    // Other values untouched.
    expect(text, contains('easy_alpha: 0.40'));
    expect(text, contains('hatch_alpha: 0.80'));

    final reset = find.byKey(const ValueKey('tuning-reset'));
    await tester.ensureVisible(reset);
    await tester.pumpAndSettle();
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(_readoutText(tester), MapStyleTuning.defaults.readout);
    await _unmount(tester);
  });
}
