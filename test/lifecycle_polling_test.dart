import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yukiai/api.dart';
import 'package:yukiai/lifecycle_polling.dart';
import 'package:yukiai/map_page.dart';
import 'package:yukiai/models.dart';
import 'package:yukiai/resorts.dart';
import 'package:yukiai/session_store.dart';

import 'get_state_fixture.dart';

/// Never reaches Supabase; counts get_state calls.
class _CountingApi extends MeetupApi {
  int getStateCalls = 0;

  @override
  Future<GroupState> getState(String memberToken) async {
    getStateCalls++;
    return parseStateResponse(getStateFixture());
  }
}

const _geolocatorChannel = MethodChannel('flutter.baseflow.com/geolocator');

Future<_CountingApi> _pumpMapPage(WidgetTester tester) async {
  // Location permission "denied forever" (index 1): no position stream.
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
  final api = _CountingApi();
  await tester.pumpWidget(
    MaterialApp(
      home: GroupMapPage(
        session: Session(
          name: 'テスト',
          groupId: 'g',
          groupToken: 'ABC123',
          memberId: 'm',
          memberToken: 't',
          expiresAt: DateTime.now().add(const Duration(hours: 8)),
        ),
        resort: kMadarao,
        api: api,
        store: SessionStore(),
        onSessionEnded: () {},
      ),
    ),
  );
  await tester.pump();
  return api;
}

/// Unmounts the page so its 20 s refresh timer is cancelled.
Future<void> _unmount(WidgetTester tester) =>
    tester.pumpWidget(const SizedBox.shrink());

const _tick = Duration(seconds: 20);

void main() {
  test('shouldPollState: only while the app is visible', () {
    expect(shouldPollState(null), isTrue);
    expect(shouldPollState(AppLifecycleState.resumed), isTrue);
    expect(shouldPollState(AppLifecycleState.inactive), isTrue);
    expect(shouldPollState(AppLifecycleState.hidden), isFalse);
    expect(shouldPollState(AppLifecycleState.paused), isFalse);
    expect(shouldPollState(AppLifecycleState.detached), isFalse);
  });

  testWidgets('get_state polling pauses in the background and refreshes '
      'immediately on resume', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final api = await _pumpMapPage(tester);
    expect(api.getStateCalls, 1); // initial load

    await tester.pump(_tick);
    expect(api.getStateCalls, 2); // foreground poll

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(_tick * 3);
    expect(api.getStateCalls, 2); // no polling while paused

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(api.getStateCalls, 3); // immediate refresh on resume

    await tester.pump(_tick);
    expect(api.getStateCalls, 4); // polling resumed
    await _unmount(tester);
  });

  testWidgets('get_state polling continues while inactive (still visible)', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final api = await _pumpMapPage(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(_tick);
    expect(api.getStateCalls, 2);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _unmount(tester);
  });
}
