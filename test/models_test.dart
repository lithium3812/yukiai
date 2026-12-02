import 'package:flutter_test/flutter_test.dart';

import 'package:ski_meetup/models.dart';

void main() {
  group('GroupState.fromJson', () {
    final state = GroupState.fromJson({
      'group_id': 'g1',
      'group_token': 'Ab3dEf6hJk12',
      'expires_at': '2026-12-16T05:00:00+09:00',
      'me': {'member_id': 'm1', 'is_host': true},
      'members': [
        {
          'member_id': 'm1',
          'name': 'けんいち',
          'is_host': true,
          'lat': 36.8536,
          'lng': 138.285,
          'accuracy': 12.0,
          'updated_at': '2026-12-15T10:00:00+09:00',
        },
        {
          'member_id': 'm2',
          'name': '友達',
          'is_host': false,
          'lat': null,
          'lng': null,
          'accuracy': null,
          'updated_at': null,
        },
      ],
      'meeting_pin': {
        'lat': 36.85,
        'lng': 138.28,
        'set_by': 'm2',
        'updated_at': '2026-12-15T09:55:00+09:00',
      },
      'messages': [
        {
          'id': 7,
          'member_id': 'm2',
          'name': '友達',
          'code': 6,
          'created_at': '2026-12-15T09:56:00+09:00',
        },
      ],
    });

    test('parses group fields and expiry', () {
      expect(state.groupId, 'g1');
      expect(state.groupToken, 'Ab3dEf6hJk12');
      expect(state.expiresAt, DateTime.parse('2026-12-16T05:00:00+09:00'));
    });

    test('parses me and host flag', () {
      expect(state.myMemberId, 'm1');
      expect(state.iAmHost, isTrue);
      expect(state.me?.name, 'けんいち');
    });

    test('member with a position parses coordinates', () {
      final me = state.members[0];
      expect(me.hasPosition, isTrue);
      expect(me.position?.latitude, 36.8536);
      expect(me.position?.longitude, 138.285);
      expect(me.accuracy, 12.0);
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
      expect(state.meetingPin?.setBy, 'm2');
    });

    test('parses messages with canned text', () {
      expect(state.messages, hasLength(1));
      expect(state.messages.single.code, 6);
      expect(state.messages.single.text, '来てほしい');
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
