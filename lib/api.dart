import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart' hide Session;

import 'device_id.dart';
import 'models.dart';

/// An error reported by the backend RPC layer. [code] is either the
/// `{error: ...}` code from the function or `network` for transport
/// failures.
class ApiException implements Exception {
  const ApiException(this.code);

  final String code;

  String get friendlyMessage => friendlyErrorMessage(code);

  @override
  String toString() => 'ApiException($code)';
}

/// Maps backend error codes to friendly Japanese messages.
String friendlyErrorMessage(String code) {
  switch (code) {
    case 'invalid_name':
      return '名前を確認してください（空欄や長すぎる名前は使えません）';
    case 'group_not_found':
      return '招待コードが見つかりませんでした。コードを確認してください';
    case 'group_expired':
      return 'このグループは終了しています';
    case 'group_full':
      return 'グループが満員で参加できません';
    case 'invalid_member':
      return 'セッションが無効です。グループに入り直してください';
    case 'invalid_position':
      return '位置情報を取得できませんでした';
    case 'not_host':
      return 'この操作はホストのみ可能です';
    case 'unknown_resort':
      return 'このスキー場は現在ご利用いただけません';
    case 'network':
      return '通信に失敗しました。電波の良い場所で再試行してください';
    case 'bad_response':
      return '最新の状態を取得できませんでした（アプリの更新が必要かもしれません）';
    default:
      return 'エラーが発生しました（$code）';
  }
}

/// Parses a get_state result. A payload that does not match the expected
/// shape (e.g. a field type changed on the server) is reported as
/// `ApiException('bad_response')` instead of escaping as a raw
/// TypeError, so callers handle it like any other API failure.
GroupState parseStateResponse(Map<String, dynamic> json) {
  try {
    return GroupState.fromJson(json);
  } on TypeError {
    throw const ApiException('bad_response');
  } on FormatException {
    throw const ApiException('bad_response');
  }
}

/// RPC parameters for update_position. [recordedAt] is the time the fix
/// was taken; it is sent as a UTC ISO-8601 string (H3: the server stores
/// it instead of its own receive time, clamped to now()).
Map<String, dynamic> positionParams(
  String memberToken, {
  required double lat,
  required double lng,
  required double accuracy,
  required DateTime recordedAt,
}) => {
  'p_member_token': memberToken,
  'p_lat': lat,
  'p_lng': lng,
  'p_accuracy': accuracy,
  'p_recorded_at': recordedAt.toUtc().toIso8601String(),
};

/// RPC parameters for create_group. [resortId] must be a registry id
/// with a seed row in `public.resorts` (migration 005); the server
/// answers `unknown_resort` otherwise.
Map<String, dynamic> createGroupParams(
  String name, {
  required String deviceId,
  required String resortId,
}) => {
  'p_name': name,
  // ADR-005: anonymous device ID for repeat-usage measurement.
  'p_device_id': deviceId,
  'p_resort_id': resortId,
};

/// Upper bound on a single RPC round trip. Without it a stalled request
/// (e.g. a dead connection on the lift) would keep callers such as the
/// position sender's `_sending` flag set indefinitely (Gemini review).
const kRpcTimeout = Duration(seconds: 15);

/// Runs one RPC [call] with a [timeout]. Any transport failure, including
/// the timeout, is reported as `ApiException('network')`.
Future<dynamic> runRpc(
  Future<dynamic> Function() call, {
  Duration timeout = kRpcTimeout,
}) async {
  try {
    return await call().timeout(timeout);
  } catch (_) {
    throw const ApiException('network');
  }
}

/// Thin wrapper over the Supabase RPC functions that make up the
/// backend contract. All data access goes through here.
class MeetupApi {
  MeetupApi([SupabaseClient? client, DeviceIdStore? deviceIdStore])
    : _client = client,
      _deviceIdStore = deviceIdStore ?? DeviceIdStore();

  SupabaseClient? _client;
  final DeviceIdStore _deviceIdStore;

  SupabaseClient get _rpc => _client ??= Supabase.instance.client;

  Future<Map<String, dynamic>> _call(
    String function,
    Map<String, dynamic> params,
  ) async {
    final dynamic result = await runRpc(
      () => _rpc.rpc(function, params: params),
    );
    if (result is Map<String, dynamic>) {
      final error = result['error'];
      if (error is String) throw ApiException(error);
      return result;
    }
    throw const ApiException('network');
  }

  /// Creates a group at [resortId]. Requires migration 005 on the
  /// server (the 3-argument create_group).
  Future<Session> createGroup(String name, String resortId) async {
    final result = await _call(
      'create_group',
      createGroupParams(
        name,
        deviceId: await _deviceIdStore.getOrCreate(),
        resortId: resortId,
      ),
    );
    return Session.fromRpcResult(result, name: name);
  }

  Future<Session> joinGroup(String groupToken, String name) async {
    final result = await _call('join_group', {
      'p_group_token': groupToken,
      'p_name': name,
      // ADR-005: anonymous device ID for repeat-usage measurement.
      'p_device_id': await _deviceIdStore.getOrCreate(),
    });
    return Session.fromRpcResult(result, name: name);
  }

  Future<GroupState> getState(String memberToken) async {
    final result = await _call('get_state', {'p_member_token': memberToken});
    return parseStateResponse(result);
  }

  Future<void> updatePosition(
    String memberToken, {
    required double lat,
    required double lng,
    required double accuracy,
    required DateTime recordedAt,
  }) async {
    await _call(
      'update_position',
      positionParams(
        memberToken,
        lat: lat,
        lng: lng,
        accuracy: accuracy,
        recordedAt: recordedAt,
      ),
    );
  }

  Future<void> setMeetingPin(
    String memberToken, {
    required double lat,
    required double lng,
  }) async {
    await _call('set_meeting_pin', {
      'p_member_token': memberToken,
      'p_lat': lat,
      'p_lng': lng,
    });
  }

  Future<void> clearMeetingPin(String memberToken) async {
    await _call('clear_meeting_pin', {'p_member_token': memberToken});
  }

  Future<void> sendMessage(String memberToken, int code) async {
    await _call('send_message', {
      'p_member_token': memberToken,
      'p_code': code,
    });
  }

  Future<void> removeMember(String memberToken, String targetMemberId) async {
    await _call('remove_member', {
      'p_member_token': memberToken,
      'p_target_member_id': targetMemberId,
    });
  }

  Future<void> leaveGroup(String memberToken) async {
    await _call('leave_group', {'p_member_token': memberToken});
  }

  Future<void> endGroup(String memberToken) async {
    await _call('end_group', {'p_member_token': memberToken});
  }
}
