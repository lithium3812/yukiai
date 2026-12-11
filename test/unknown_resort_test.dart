import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yukiai/api.dart';
import 'package:yukiai/main.dart';
import 'package:yukiai/map_page.dart';
import 'package:yukiai/models.dart';
import 'package:yukiai/resorts.dart';
import 'package:yukiai/session_store.dart';

import 'get_state_fixture.dart';

/// Never reaches Supabase. get_state answers with the real fixture
/// (first member at 36.8536, 138.285) or fails like an offline phone.
class _FakeApi extends MeetupApi {
  _FakeApi({this.online = false});

  final bool online;
  final List<String> left = [];

  @override
  Future<GroupState> getState(String memberToken) async {
    if (!online) throw const ApiException('network');
    return parseStateResponse(getStateFixture()..['resort_id'] = 'nowhere');
  }

  @override
  Future<void> leaveGroup(String memberToken) async => left.add(memberToken);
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

Map<String, Object> _storedSession({String? resortId}) => {
  'session': jsonEncode({
    'name': 'テスト',
    'group_id': 'g',
    'group_token': 'Ab3dEf6hJk12',
    'member_id': 'm',
    'member_token': 't',
    'expires_at': DateTime.now()
        .add(const Duration(hours: 8))
        .toUtc()
        .toIso8601String(),
    'resort_id': ?resortId,
  }),
};

final _dialog = find.byKey(const ValueKey('unknown-resort-dialog'));
const _dialogText = 'このグループのスキー場はこのアプリでは表示できません。アプリを更新してください';

/// Unmounts the page so its 20 s refresh timer is cancelled.
Future<void> _unmount(WidgetTester tester) =>
    tester.pumpWidget(const SizedBox.shrink());

Future<void> _pumpGate(WidgetTester tester, _FakeApi api) async {
  await tester.pumpWidget(YukiaiApp(api: api, store: SessionStore()));
  await tester.pump(); // session restored
  await tester.pump(); // post-frame dialog
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('SessionGate: unknown resort_id shows the update dialog', (
    tester,
  ) async {
    _mockGeolocator(tester);
    SharedPreferences.setMockInitialValues(_storedSession(resortId: 'nowhere'));
    await _pumpGate(tester, _FakeApi());

    expect(_dialog, findsOneWidget);
    expect(find.text(_dialogText), findsOneWidget);
    expect(find.text('グループを抜ける'), findsOneWidget);
    expect(find.text('このまま使う'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('SessionGate: legacy session without resort_id opens Madarao', (
    tester,
  ) async {
    _mockGeolocator(tester);
    SharedPreferences.setMockInitialValues(_storedSession());
    await _pumpGate(tester, _FakeApi());

    expect(_dialog, findsNothing);
    final page = tester.widget<GroupMapPage>(find.byType(GroupMapPage));
    expect(page.resort, same(kMadarao));
    expect(page.session.resortId, 'madarao');
    // ADR-009 bounds still apply, and the pseudo-3D toggle is offered.
    final options = tester.widget<FlutterMap>(find.byType(FlutterMap)).options;
    expect(options.cameraConstraint, isA<ContainCameraCenter>());
    expect(find.text('疑似3D'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('SessionGate: known resort_id opens that resort', (tester) async {
    _mockGeolocator(tester);
    SharedPreferences.setMockInitialValues(_storedSession(resortId: 'madarao'));
    await _pumpGate(tester, _FakeApi());

    expect(_dialog, findsNothing);
    expect(
      tester.widget<GroupMapPage>(find.byType(GroupMapPage)).resort,
      same(kMadarao),
    );
    await _unmount(tester);
  });

  testWidgets('Keep: degraded map without bounds, overlay or hillshade, '
      'centred on the first member position', (tester) async {
    _mockGeolocator(tester);
    SharedPreferences.setMockInitialValues(_storedSession(resortId: 'nowhere'));
    final api = _FakeApi(online: true);
    await _pumpGate(tester, api);

    await tester.tap(find.text('このまま使う'));
    await tester.pumpAndSettle();

    expect(_dialog, findsNothing);
    expect(find.text('合流マップ'), findsOneWidget);
    expect(api.left, isEmpty);
    final options = tester.widget<FlutterMap>(find.byType(FlutterMap)).options;
    expect(
      options.cameraConstraint,
      isNot(isA<ContainCameraCenter>()),
    );
    expect(find.byType(PolygonLayer), findsNothing);
    expect(find.text('疑似3D'), findsNothing);

    final camera = MapCamera.of(tester.element(find.byType(TileLayer).first));
    expect(camera.center.latitude, closeTo(36.8536, 1e-6));
    expect(camera.center.longitude, closeTo(138.285, 1e-6));
    expect(camera.zoom, kDegradedMapZoom);
    expect(camera.center, isNot(const LatLng(36.2, 138.25)));
    await _unmount(tester);
  });

  testWidgets('Leave: leaves the group and returns to the home page', (
    tester,
  ) async {
    _mockGeolocator(tester);
    SharedPreferences.setMockInitialValues(_storedSession(resortId: 'nowhere'));
    final api = _FakeApi();
    await _pumpGate(tester, api);

    await tester.tap(find.text('グループを抜ける'));
    await tester.pumpAndSettle();

    expect(api.left, ['t']);
    expect(find.byType(GroupMapPage), findsNothing);
    expect(find.text('参加する'), findsOneWidget);
    expect(await SessionStore().loadSession(), isNull);
  });
}
