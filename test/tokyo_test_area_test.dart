import 'package:flutter_map/flutter_map.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yukiai/api.dart';
import 'package:yukiai/home_page.dart';
import 'package:yukiai/invite.dart';
import 'package:yukiai/map_page.dart';
import 'package:yukiai/models.dart';
import 'package:yukiai/pistes.dart';
import 'package:yukiai/resorts.dart';
import 'package:yukiai/session_store.dart';

import 'get_state_fixture.dart';

/// The dev-only Tokyo test area (DEV_PANEL builds): registry membership,
/// entry values, and an empty overlay that renders cleanly.

/// Never reaches Supabase.
class _FakeApi extends MeetupApi {
  @override
  Future<GroupState> getState(String memberToken) async =>
      parseStateResponse(getStateFixture());
}

const _geolocatorChannel = MethodChannel('flutter.baseflow.com/geolocator');

void _mockGeolocator(WidgetTester tester) {
  // "Denied forever" (index 1): no position stream is started.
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
}

Session _session() => Session(
  name: 'テスト',
  groupId: 'g',
  groupToken: 'Ab3dEf6hJk12',
  memberId: 'm',
  memberToken: 't',
  expiresAt: DateTime.now().add(const Duration(hours: 8)),
  resortId: 'tokyo_test',
);

void main() {
  group('registry membership', () {
    test('production registry (this build) has no tokyo_test', () {
      // flutter test runs without DEV_PANEL, like a production build.
      expect(kResorts, [kMadarao, kShigaKogen]);
      expect([for (final r in kResorts) r.id], isNot(contains('tokyo_test')));
      expect(resortById('tokyo_test'), isNull);
    });

    test('resortRegistry(devPanel: false) is the production set', () {
      expect(resortRegistry(devPanel: false), [kMadarao, kShigaKogen]);
    });

    test('resortRegistry(devPanel: true) appends the Tokyo test area', () {
      expect(resortRegistry(devPanel: true), [
        kMadarao,
        kShigaKogen,
        kTokyoTest,
      ]);
    });
  });

  group('kTokyoTest entry', () {
    test('id and names', () {
      expect(kTokyoTest.id, 'tokyo_test');
      expect(kTokyoTest.id, matches(RegExp(r'^[a-z0-9_]{2,32}$')));
      expect(kTokyoTest.name, '東京（テスト）');
      expect(kTokyoTest.shortName, '東京');
    });

    test('bounds cover the 23 wards and contain the centre', () {
      final b = kTokyoTest.cameraBounds;
      expect(b.south, 35.53);
      expect(b.west, 139.56);
      expect(b.north, 35.82);
      expect(b.east, 139.92);
      expect(b.contains(kTokyoTest.center), isTrue);
    });

    test('zooms let the whole area be seen', () {
      expect(kTokyoTest.initialZoom, 12);
      expect(kTokyoTest.minZoom, inInclusiveRange(10.5, 11));
      expect(kTokyoTest.minZoom, lessThanOrEqualTo(kTokyoTest.initialZoom));
    });

    test('has no pistes asset and no hillshade', () {
      expect(kTokyoTest.pistesAsset, isNull);
      expect(kTokyoTest.hillshade, isNull);
    });

    test('the copied invite text still yields the token', () {
      final text = inviteCopyText(
        'Ab3dEf6hJk12',
        resortName: kTokyoTest.shortName,
      );
      expect(extractInviteToken(text), 'Ab3dEf6hJk12');
    });
  });

  test('loadResortOverlay gives an empty overlay without an asset', () async {
    final overlay = await loadResortOverlay(kTokyoTest);
    expect(overlay.areas, isEmpty);
    expect(overlay.lifts, isEmpty);
  });

  testWidgets('map renders the Tokyo test area with an empty overlay', (
    tester,
  ) async {
    _mockGeolocator(tester);
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: GroupMapPage(
          session: _session(),
          resort: kTokyoTest,
          api: _FakeApi(),
          store: SessionStore(),
          onSessionEnded: () {},
          devPanelEnabled: true,
        ),
      ),
    );
    await tester.pump(); // overlay loaded, first get_state
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(find.text('合流マップ'), findsOneWidget);
    // A known resort: no update dialog, camera held inside the bounds.
    expect(find.byKey(const ValueKey('unknown-resort-dialog')), findsNothing);
    final options = tester.widget<FlutterMap>(find.byType(FlutterMap)).options;
    expect(options.cameraConstraint, isA<ContainCameraCenter>());
    expect(options.minZoom, kTokyoTest.minZoom);
    expect(options.initialZoom, kTokyoTest.initialZoom);
    // No pistes, lifts or hillshade toggle.
    expect(find.byType(PolygonLayer), findsNothing);
    expect(find.text('疑似3D'), findsNothing);

    // Unmount so the page's 20 s refresh timer is cancelled.
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('dev registry: the picker offers the Tokyo test area', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: HomePage(
          api: _FakeApi(),
          store: SessionStore(),
          onJoined: (_) {},
          resorts: resortRegistry(devPanel: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('resort-picker')));
    await tester.pumpAndSettle();
    expect(find.text('東京（テスト）'), findsOneWidget);
    await tester.tap(find.text('東京（テスト）'));
    await tester.pumpAndSettle();
    expect(find.text('スキー場：東京'), findsOneWidget);
  });
}
