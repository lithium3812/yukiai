import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:yukiai/api.dart';

import 'get_state_fixture.dart';

Matcher throwsApiException(String code) =>
    throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

void main() {
  group('parseStateResponse', () {
    test('parses the real get_state output', () {
      final state = parseStateResponse(getStateFixture());
      expect(state.members, hasLength(2));
      expect(state.messages.single.id, '4401b7bb-a7ea-4e20-86b1-83e5f3559a4c');
    });

    test('a numeric message id is reported as bad_response', () {
      final json = getStateFixture();
      final message = (json['messages'] as List<dynamic>).single as Map;
      json['messages'] = <dynamic>[
        {...message, 'id': 7}, // the pre-fix client's assumed shape
      ];
      expect(
        () => parseStateResponse(json),
        throwsApiException('bad_response'),
      );
    });

    test('missing members is reported as bad_response', () {
      final json = getStateFixture()..remove('members');
      expect(
        () => parseStateResponse(json),
        throwsApiException('bad_response'),
      );
    });

    test('an unparseable timestamp is reported as bad_response', () {
      final json = getStateFixture()..['expires_at'] = 'not a time';
      expect(
        () => parseStateResponse(json),
        throwsApiException('bad_response'),
      );
    });
  });

  test('bad_response has a friendly message', () {
    expect(
      friendlyErrorMessage('bad_response'),
      '最新の状態を取得できませんでした（アプリの更新が必要かもしれません）',
    );
    expect(
      const ApiException('bad_response').friendlyMessage,
      friendlyErrorMessage('bad_response'),
    );
  });

  test('unknown_resort has a friendly message', () {
    // Returned by create_group (migration 005) for a resort id the
    // server has no seed row for.
    expect(friendlyErrorMessage('unknown_resort'), 'このスキー場は現在ご利用いただけません');
    expect(
      const ApiException('unknown_resort').friendlyMessage,
      friendlyErrorMessage('unknown_resort'),
    );
  });

  test('createGroupParams sends p_resort_id with name and device id', () {
    expect(
      createGroupParams('けんいち', deviceId: 'dev-uuid', resortId: 'madarao'),
      {'p_name': 'けんいち', 'p_device_id': 'dev-uuid', 'p_resort_id': 'madarao'},
    );
  });

  group('positionParams', () {
    test('sends the fix time as a UTC ISO-8601 p_recorded_at', () {
      // 10:05 JST expressed as UTC.
      final at = DateTime.utc(2026, 12, 15, 1, 5, 30, 250);
      final params = positionParams(
        'tok',
        lat: 36.85,
        lng: 138.28,
        accuracy: 8,
        recordedAt: at,
      );
      expect(params, {
        'p_member_token': 'tok',
        'p_lat': 36.85,
        'p_lng': 138.28,
        'p_accuracy': 8.0,
        'p_recorded_at': '2026-12-15T01:05:30.250Z',
      });
    });

    test('a local fix time is converted to UTC', () {
      final local = DateTime(2026, 12, 15, 10, 5);
      final sent =
          positionParams(
                'tok',
                lat: 0,
                lng: 0,
                accuracy: 0,
                recordedAt: local,
              )['p_recorded_at']
              as String;
      expect(sent, endsWith('Z'));
      expect(DateTime.parse(sent), local.toUtc());
    });
  });

  group('runRpc', () {
    test('returns the call result', () async {
      expect(await runRpc(() async => {'ok': true}), {'ok': true});
    });

    test('a call that never completes times out as network', () async {
      final never = Completer<dynamic>();
      await expectLater(
        runRpc(() => never.future, timeout: const Duration(milliseconds: 10)),
        throwsApiException('network'),
      );
    });

    test('a transport error is reported as network', () async {
      await expectLater(
        runRpc(() async => throw Exception('socket closed')),
        throwsApiException('network'),
      );
    });

    test('the default timeout is 15 s', () {
      expect(kRpcTimeout, const Duration(seconds: 15));
    });
  });
}
