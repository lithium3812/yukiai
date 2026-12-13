import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yukiai/api.dart';
import 'package:yukiai/main.dart';
import 'package:yukiai/map_page.dart';
import 'package:yukiai/member_markers.dart';
import 'package:yukiai/models.dart';
import 'package:yukiai/session_store.dart';

import 'get_state_fixture.dart';

/// Never reaches Supabase. get_state answers with [response] (mutable
/// between polls) or throws [error] once set.
class _ScriptedApi extends MeetupApi {
  Map<String, dynamic> response = getStateFixture();
  ApiException? error;

  @override
  Future<GroupState> getState(String memberToken) async {
    final e = error;
    if (e != null) throw e;
    return parseStateResponse(response);
  }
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

Map<String, Object> _storedSession() => {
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
    'resort_id': 'madarao',
  }),
};

const _tick = Duration(seconds: 20);

Future<_ScriptedApi> _pumpGate(WidgetTester tester) async {
  _mockGeolocator(tester);
  SharedPreferences.setMockInitialValues(_storedSession());
  final api = _ScriptedApi();
  await tester.pumpWidget(YukiaiApp(api: api, store: SessionStore()));
  await tester.pump(); // session restored
  await tester.pump(); // first get_state
  expect(find.byType(GroupMapPage), findsOneWidget);
  return api;
}

Future<void> _openSheet(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  expect(find.byType(BottomSheet), findsOneWidget);
}

/// Unmounts the page so its 20 s refresh timer is cancelled.
Future<void> _unmount(WidgetTester tester) =>
    tester.pumpWidget(const SizedBox.shrink());

void main() {
  testWidgets('messages sheet shows a message that arrives while it is open', (
    tester,
  ) async {
    final api = await _pumpGate(tester);
    await _openSheet(tester, '定型文');
    expect(find.text('ゆき：もうすぐ着く'), findsNothing);

    (api.response['messages'] as List).add({
      'id': '9f0c1d2e-0000-4000-8000-000000000001',
      'code': 5,
      'name': 'ゆき',
      'member_id': 'f3548610-cc42-451c-a829-e3b27d582015',
      'created_at': '2026-12-08T17:00:00.000000+00:00',
    });
    await tester.pump(_tick); // background poll, sheet still open
    await tester.pump();

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('ゆき：もうすぐ着く'),
      ),
      findsOneWidget,
    );
    await _unmount(tester);
  });

  testWidgets('members sheet shows a member who joins while it is open', (
    tester,
  ) async {
    final api = await _pumpGate(tester);
    await _openSheet(tester, 'メンバー');
    expect(find.text('ゆう'), findsNothing);

    (api.response['members'] as List).add({
      'lat': null,
      'lng': null,
      'name': 'ゆう',
      'is_host': false,
      'accuracy': null,
      'member_id': '5d7e3c1a-0000-4000-8000-000000000002',
      'updated_at': null,
    });
    await tester.pump(_tick);
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('ゆう'),
      ),
      findsOneWidget,
    );
    await _unmount(tester);
  });

  testWidgets('session end closes open sheet and dialog before HomePage', (
    tester,
  ) async {
    final api = await _pumpGate(tester);
    await _openSheet(tester, 'メンバー');
    // A dialog stacked on the sheet: the host's "remove member" confirm.
    await tester.tap(find.byTooltip('メンバーを外す'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsOneWidget);

    api.error = const ApiException('group_expired');
    await tester.pump(_tick);
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(GroupMapPage), findsNothing);
    expect(find.text('参加する'), findsOneWidget); // HomePage
    expect(await SessionStore().loadSession(), isNull);
  });

  testWidgets('map draws me as an arrow and a friend as a dot', (tester) async {
    final api = await _pumpGate(tester);
    // The fixture's friend has no position yet; give one.
    final friend = (api.response['members'] as List)[1] as Map;
    friend['lat'] = 36.852;
    friend['lng'] = 138.283;
    friend['updated_at'] = '2026-12-08T16:53:57.590584+00:00';
    await tester.pump(_tick);
    await tester.pump();

    expect(find.byType(SelfMarker), findsOneWidget);
    expect(find.byType(FriendMarker), findsOneWidget);
    // Chip = name part + '・freshness' part (only the name ellipsizes).
    expect(
      find.descendant(of: find.byType(SelfMarker), matching: find.text('ゆき')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(FriendMarker), matching: find.text('あい')),
      findsOneWidget,
    );
    for (final marker in [SelfMarker, FriendMarker]) {
      expect(
        find.descendant(
          of: find.byType(marker),
          matching: find.textContaining('・'),
        ),
        findsOneWidget,
      );
    }
    expect(find.byIcon(Icons.location_pin), findsNothing);
    await _unmount(tester);
  });
}
