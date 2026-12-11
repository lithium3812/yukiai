import 'package:flutter_test/flutter_test.dart';

import 'package:yukiai/models.dart';
import 'package:yukiai/resorts.dart';

import 'get_state_fixture.dart';

void main() {
  group('GroupState.fromJson', () {
    // Real get_state output (see get_state_fixture.dart).
    final state = GroupState.fromJson(getStateFixture());
    const hostId = 'f3548610-cc42-451c-a829-e3b27d582015';
    const friendId = '3ab1929a-1fe9-44b0-bc63-39555076695c';
    // 2026-12-08T16:53:57.590584+00:00
    final serverInstant = DateTime.utc(2026, 12, 8, 16, 53, 57, 590, 584);

    test('parses group fields and expiry', () {
      expect(state.groupId, '11692740-ba9e-4161-a5c3-0b2fac458d38');
      expect(state.groupToken, '2RBDY5AQGR5C');
      expect(state.expiresAt, DateTime.utc(2026, 12, 9, 20));
    });

    test('parses me and host flag', () {
      expect(state.myMemberId, hostId);
      expect(state.iAmHost, isTrue);
      expect(state.me?.name, 'ゆき');
    });

    test('member with a position parses coordinates', () {
      final me = state.members[0];
      expect(me.hasPosition, isTrue);
      expect(me.position?.latitude, 36.8536);
      expect(me.position?.longitude, 138.285);
      expect(me.accuracy, 12.0); // sent as JSON int 12
    });

    test('server timestamps parse as the exact UTC instant', () {
      final updatedAt = state.members[0].updatedAt!;
      expect(updatedAt.isUtc, isTrue);
      expect(updatedAt, serverInstant);
      expect(updatedAt.microsecond, 584);
    });

    test('member without a position has null position', () {
      final friend = state.members[1];
      expect(friend.hasPosition, isFalse);
      expect(friend.position, isNull);
      expect(friend.updatedAt, isNull);
    });

    test('parses the meeting pin', () {
      expect(state.meetingPin, isNotNull);
      expect(state.meetingPin?.position.latitude, 36.85);
      expect(state.meetingPin?.setBy, friendId);
      expect(state.meetingPin?.updatedAt, serverInstant);
    });

    test('parses messages with uuid ids and canned text', () {
      expect(state.messages, hasLength(1));
      final message = state.messages.single;
      expect(message.id, '4401b7bb-a7ea-4e20-86b1-83e5f3559a4c');
      expect(message.memberId, friendId);
      expect(message.code, 6);
      expect(message.text, '来てほしい');
      expect(message.createdAt.isUtc, isTrue);
      expect(message.createdAt, serverInstant);
    });

    test('fixture without resort_id defaults to madarao', () {
      // Captured before migration 005, so it has no resort_id.
      expect(getStateFixture().containsKey('resort_id'), isFalse);
      expect(state.resortId, 'madarao');
    });

    test('parses resort_id when present', () {
      final withResort = GroupState.fromJson(
        getStateFixture()..['resort_id'] = 'hakuba_x',
      );
      expect(withResort.resortId, 'hakuba_x');
    });

    test('null meeting pin parses as null', () {
      final noPin = GroupState.fromJson({
        'group_id': 'g1',
        'group_token': 'Ab3dEf6hJk12',
        'expires_at': '2026-12-16T05:00:00+09:00',
        'me': {'member_id': 'm1', 'is_host': false},
        'members': <dynamic>[],
        'meeting_pin': null,
        'messages': <dynamic>[],
      });
      expect(noPin.meetingPin, isNull);
      expect(noPin.iAmHost, isFalse);
    });
  });

  group('Session', () {
    test('round-trips through JSON and the RPC result shape', () {
      final session = Session.fromRpcResult({
        'group_id': 'g1',
        'group_token': 'Ab3dEf6hJk12',
        'member_id': 'm1',
        'member_token': 'secret-token',
        'expires_at': '2026-12-16T05:00:00+09:00',
      }, name: 'けんいち');
      final restored = Session.fromJson(session.toJson());
      expect(restored.groupId, 'g1');
      expect(restored.groupToken, 'Ab3dEf6hJk12');
      expect(restored.memberToken, 'secret-token');
      expect(restored.name, 'けんいち');
      expect(restored.expiresAt, session.expiresAt);
      expect(restored.resortId, 'madarao');
    });

    test('fromRpcResult reads resort_id and toJson persists it', () {
      final session = Session.fromRpcResult({
        'group_id': 'g1',
        'group_token': 'Ab3dEf6hJk12',
        'member_id': 'm1',
        'member_token': 'secret-token',
        'expires_at': '2026-12-16T05:00:00+09:00',
        'resort_id': 'hakuba_x',
      }, name: 'けんいち');
      expect(session.resortId, 'hakuba_x');
      expect(session.toJson()['resort_id'], 'hakuba_x');
      expect(Session.fromJson(session.toJson()).resortId, 'hakuba_x');
    });

    test('fromRpcResult without resort_id defaults to madarao', () {
      final session = Session.fromRpcResult({
        'group_id': 'g1',
        'group_token': 'Ab3dEf6hJk12',
        'member_id': 'm1',
        'member_token': 'secret-token',
        'expires_at': '2026-12-16T05:00:00+09:00',
      }, name: 'けんいち');
      expect(session.resortId, 'madarao');
    });

    test('a session saved by a pre-R3 build restores as madarao', () {
      // Exactly the keys the old toJson wrote: no resort_id.
      final legacy = Session.fromJson({
        'name': 'けんいち',
        'group_id': 'g1',
        'group_token': 'Ab3dEf6hJk12',
        'member_id': 'm1',
        'member_token': 'secret-token',
        'expires_at': '2026-12-15T20:00:00.000Z',
      });
      expect(legacy.resortId, kDefaultResortId);
      expect(legacy.groupToken, 'Ab3dEf6hJk12');
    });

    test('isExpiredAt honours the expiry instant', () {
      final session = Session(
        name: 'a',
        groupId: 'g',
        groupToken: 't',
        memberId: 'm',
        memberToken: 's',
        expiresAt: DateTime(2026, 12, 16, 5),
      );
      expect(session.isExpiredAt(DateTime(2026, 12, 16, 4, 59)), isFalse);
      expect(session.isExpiredAt(DateTime(2026, 12, 16, 5, 1)), isTrue);
    });
  });
}
