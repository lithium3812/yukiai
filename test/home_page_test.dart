import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yukiai/api.dart';
import 'package:yukiai/home_page.dart';
import 'package:yukiai/models.dart';
import 'package:yukiai/resorts.dart';
import 'package:yukiai/session_store.dart';

/// Records create/join calls instead of reaching Supabase. The returned
/// session carries the resort the server would report.
class _RecordingApi extends MeetupApi {
  _RecordingApi({this.joinResortId = 'madarao'});

  final String joinResortId;
  final List<String> createdResortIds = [];
  final List<String> joinedTokens = [];

  Session _session(String name, String resortId) => Session(
    name: name,
    groupId: 'g',
    groupToken: 'Ab3dEf6hJk12',
    memberId: 'm',
    memberToken: 't',
    expiresAt: DateTime.now().add(const Duration(hours: 8)),
    resortId: resortId,
  );

  @override
  Future<Session> createGroup(String name, String resortId) async {
    createdResortIds.add(resortId);
    return _session(name, resortId);
  }

  @override
  Future<Session> joinGroup(String groupToken, String name) async {
    joinedTokens.add(groupToken);
    return _session(name, joinResortId);
  }
}

/// A made-up second resort; only its id and names matter here.
final Resort _otherResort = Resort(
  id: 'test_kogen',
  name: 'テスト高原スキー場',
  shortName: 'テスト高原',
  center: const LatLng(36.7, 138.5),
  cameraBounds: LatLngBounds(
    const LatLng(36.68, 138.48),
    const LatLng(36.72, 138.52),
  ),
  initialZoom: 14,
  minZoom: 13,
  pistesAsset: 'assets/madarao_pistes.geojson',
);

final _picker = find.byKey(const ValueKey('resort-picker'));

Future<List<Session>> _pumpHome(
  WidgetTester tester,
  MeetupApi api, {
  List<Resort>? resorts,
}) async {
  final joined = <Session>[];
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(
        api: api,
        store: SessionStore(),
        onJoined: joined.add,
        resorts: resorts,
      ),
    ),
  );
  await tester.pumpAndSettle(); // last name / last resort loaded
  return joined;
}

Future<void> _enterName(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField).first, 'テスト');
}

Future<void> _tapCreate(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'グループを作る'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('UI test ids (.maestro/) stay on the home form controls', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpHome(tester, _RecordingApi());

    Finder byId(String id) => find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.identifier == id,
    );
    expect(
      find.descendant(of: byId('name-field'), matching: find.byType(TextField)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: byId('create-group-button'),
        matching: find.widgetWithText(FilledButton, 'グループを作る'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: byId('invite-code-field'),
        matching: find.byType(TextField),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: byId('join-group-button'),
        matching: find.widgetWithText(FilledButton, '参加する'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('1 resort: no picker, create sends madarao', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _RecordingApi();
    final joined = await _pumpHome(tester, api, resorts: [kMadarao]);

    expect(_picker, findsNothing);
    expect(find.textContaining('スキー場：'), findsNothing);

    await _enterName(tester);
    await _tapCreate(tester);

    expect(api.createdResortIds, ['madarao']);
    expect(joined.single.resortId, 'madarao');
    expect(await SessionStore().loadLastResortId(), 'madarao');
  });

  testWidgets('default registry (Madarao + Shiga Kogen) shows the picker', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpHome(tester, _RecordingApi());

    expect(kResorts, hasLength(2));
    expect(_picker, findsOneWidget);
    expect(find.text('スキー場：${kMadarao.shortName}'), findsOneWidget);
  });

  testWidgets('2 resorts: picker shown, pre-filled with the first entry '
      'when nothing was used before', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _RecordingApi();
    await _pumpHome(tester, api, resorts: [kMadarao, _otherResort]);

    expect(_picker, findsOneWidget);
    expect(find.text('スキー場：斑尾高原'), findsOneWidget);
    expect(find.text('▸ 変更'), findsOneWidget);

    await _enterName(tester);
    await _tapCreate(tester);
    expect(api.createdResortIds, ['madarao']);
  });

  testWidgets('2 resorts: pre-filled from last_resort_id', (tester) async {
    SharedPreferences.setMockInitialValues({'last_resort_id': 'test_kogen'});
    final api = _RecordingApi();
    await _pumpHome(tester, api, resorts: [kMadarao, _otherResort]);

    expect(find.text('スキー場：テスト高原'), findsOneWidget);

    await _enterName(tester);
    await _tapCreate(tester);
    expect(api.createdResortIds, ['test_kogen']);
  });

  testWidgets('2 resorts: a last_resort_id unknown to the registry falls '
      'back to the first entry', (tester) async {
    SharedPreferences.setMockInitialValues({'last_resort_id': 'nowhere'});
    final api = _RecordingApi();
    await _pumpHome(tester, api, resorts: [kMadarao, _otherResort]);

    expect(find.text('スキー場：斑尾高原'), findsOneWidget);
  });

  testWidgets('2 resorts: changing the picker changes the RPC arg and the '
      'stored last resort', (tester) async {
    SharedPreferences.setMockInitialValues({'last_resort_id': 'madarao'});
    final api = _RecordingApi();
    final joined = await _pumpHome(
      tester,
      api,
      resorts: [kMadarao, _otherResort],
    );
    expect(find.text('スキー場：斑尾高原'), findsOneWidget);

    await tester.tap(_picker);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('resort-picker-sheet')), findsOneWidget);
    await tester.tap(find.text('テスト高原スキー場'));
    await tester.pumpAndSettle();

    expect(find.text('スキー場：テスト高原'), findsOneWidget);

    await _enterName(tester);
    await _tapCreate(tester);

    expect(api.createdResortIds, ['test_kogen']);
    expect(joined.single.resortId, 'test_kogen');
    expect(await SessionStore().loadLastResortId(), 'test_kogen');
  });

  testWidgets('join never shows a picker and stores the joined resort', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final api = _RecordingApi(joinResortId: 'test_kogen');
    final joined = await _pumpHome(
      tester,
      api,
      resorts: [kMadarao, _otherResort],
    );

    await _enterName(tester);
    await tester.enterText(find.byType(TextField).last, 'Ab3dEf6hJk12');
    final joinButton = find.widgetWithText(FilledButton, '参加する');
    await tester.ensureVisible(joinButton);
    await tester.pumpAndSettle();
    await tester.tap(joinButton);
    await tester.pumpAndSettle();

    expect(api.joinedTokens, ['Ab3dEf6hJk12']);
    expect(api.createdResortIds, isEmpty);
    expect(find.byKey(const ValueKey('resort-picker-sheet')), findsNothing);
    expect(joined.single.resortId, 'test_kogen');
    expect(await SessionStore().loadLastResortId(), 'test_kogen');
  });
}
