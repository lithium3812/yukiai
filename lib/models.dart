import 'package:latlong2/latlong.dart';

import 'resorts.dart';

/// The fixed set of one-tap canned messages (MVP spec). Code 6 is the
/// "come here" call and is shown prominently in the UI.
const Map<int, String> kCannedMessages = {
  1: 'ここで待ってる',
  2: '先に下りてる',
  3: 'リフトで上がるね',
  4: '休憩中（レストハウス）',
  5: 'もうすぐ着く',
  6: '来てほしい',
};

/// Display text for a canned message [code]; unknown codes (sent by a
/// newer app version) fall back to a generic label.
String cannedMessageText(int code) =>
    kCannedMessages[code] ?? '（メッセージ $code）';

/// The local user's membership in a day group. Persisted between
/// launches so re-opening the app rejoins the same group.
class Session {
  const Session({
    required this.name,
    required this.groupId,
    required this.groupToken,
    required this.memberId,
    required this.memberToken,
    required this.expiresAt,
    this.resortId = kDefaultResortId,
  });

  final String name;
  final String groupId;
  final String groupToken;
  final String memberId;
  final String memberToken;
  final DateTime expiresAt;

  /// The group's resort (`groups.resort_id`, migration 005). Sessions
  /// saved by builds before R3, and RPC results without the key, default
  /// to [kDefaultResortId]. May be an id this build does not know (a
  /// group created by a newer build); resolve it with `resortById`.
  final String resortId;

  bool isExpiredAt(DateTime now) => !expiresAt.isAfter(now);

  /// Builds a session from the create_group / join_group RPC result.
  factory Session.fromRpcResult(
    Map<String, dynamic> json, {
    required String name,
  }) {
    return Session(
      name: name,
      groupId: json['group_id'] as String,
      groupToken: json['group_token'] as String,
      memberId: json['member_id'] as String,
      memberToken: json['member_token'] as String,
      expiresAt: DateTime.parse(json['expires_at'] as String),
      resortId: json['resort_id'] as String? ?? kDefaultResortId,
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'group_id': groupId,
    'group_token': groupToken,
    'member_id': memberId,
    'member_token': memberToken,
    'expires_at': expiresAt.toIso8601String(),
    'resort_id': resortId,
  };

  factory Session.fromJson(Map<String, dynamic> json) {
    return Session(
      name: json['name'] as String,
      groupId: json['group_id'] as String,
      groupToken: json['group_token'] as String,
      memberId: json['member_id'] as String,
      memberToken: json['member_token'] as String,
      expiresAt: DateTime.parse(json['expires_at'] as String),
      resortId: json['resort_id'] as String? ?? kDefaultResortId,
    );
  }
}

/// One member's entry in the get_state response. [lat]/[lng] are null
/// until the member has sent a first position.
class MemberState {
  const MemberState({
    required this.memberId,
    required this.name,
    required this.isHost,
    required this.lat,
    required this.lng,
    required this.accuracy,
    required this.updatedAt,
  });

  final String memberId;
  final String name;
  final bool isHost;
  final double? lat;
  final double? lng;
  final double? accuracy;
  final DateTime? updatedAt;

  bool get hasPosition => lat != null && lng != null && updatedAt != null;

  LatLng? get position => hasPosition ? LatLng(lat!, lng!) : null;

  factory MemberState.fromJson(Map<String, dynamic> json) {
    return MemberState(
      memberId: json['member_id'] as String,
      name: json['name'] as String,
      isHost: json['is_host'] as bool? ?? false,
      lat: (json['lat'] as num?)?.toDouble(),
      lng: (json['lng'] as num?)?.toDouble(),
      accuracy: (json['accuracy'] as num?)?.toDouble(),
      updatedAt: json['updated_at'] == null
          ? null
          : DateTime.parse(json['updated_at'] as String),
    );
  }
}

/// The shared meeting pin, if one is set.
class MeetingPin {
  const MeetingPin({
    required this.lat,
    required this.lng,
    required this.setBy,
    required this.updatedAt,
  });

  final double lat;
  final double lng;
  final String? setBy;
  final DateTime updatedAt;

  LatLng get position => LatLng(lat, lng);

  factory MeetingPin.fromJson(Map<String, dynamic> json) {
    return MeetingPin(
      lat: (json['lat'] as num).toDouble(),
      lng: (json['lng'] as num).toDouble(),
      setBy: json['set_by'] as String?,
      updatedAt: DateTime.parse(json['updated_at'] as String),
    );
  }
}

/// One canned message in the group feed.
class GroupMessage {
  const GroupMessage({
    required this.id,
    required this.memberId,
    required this.name,
    required this.code,
    required this.createdAt,
  });

  /// uuid string (messages.id is a uuid in the schema).
  final String id;
  final String memberId;
  final String name;
  final int code;
  final DateTime createdAt;

  String get text => cannedMessageText(code);

  factory GroupMessage.fromJson(Map<String, dynamic> json) {
    return GroupMessage(
      id: json['id'] as String,
      memberId: json['member_id'] as String,
      name: json['name'] as String,
      code: (json['code'] as num).toInt(),
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }
}

/// The full group snapshot returned by get_state.
class GroupState {
  const GroupState({
    required this.groupId,
    required this.groupToken,
    required this.expiresAt,
    this.resortId = kDefaultResortId,
    required this.myMemberId,
    required this.iAmHost,
    required this.members,
    required this.meetingPin,
    required this.messages,
  });

  final String groupId;
  final String groupToken;
  final DateTime expiresAt;

  /// The group's resort as the server reports it; [kDefaultResortId]
  /// when absent (pre-migration-005 server). The map follows
  /// `Session.resortId`; this is informational.
  final String resortId;

  final String myMemberId;
  final bool iAmHost;
  final List<MemberState> members;
  final MeetingPin? meetingPin;

  /// Newest first, at most 20.
  final List<GroupMessage> messages;

  MemberState? get me {
    for (final m in members) {
      if (m.memberId == myMemberId) return m;
    }
    return null;
  }

  factory GroupState.fromJson(Map<String, dynamic> json) {
    final me = json['me'] as Map<String, dynamic>;
    return GroupState(
      groupId: json['group_id'] as String,
      groupToken: json['group_token'] as String,
      expiresAt: DateTime.parse(json['expires_at'] as String),
      resortId: json['resort_id'] as String? ?? kDefaultResortId,
      myMemberId: me['member_id'] as String,
      iAmHost: me['is_host'] as bool? ?? false,
      members: [
        for (final m in json['members'] as List<dynamic>)
          MemberState.fromJson(m as Map<String, dynamic>),
      ],
      meetingPin: json['meeting_pin'] == null
          ? null
          : MeetingPin.fromJson(json['meeting_pin'] as Map<String, dynamic>),
      messages: [
        for (final m in json['messages'] as List<dynamic>)
          GroupMessage.fromJson(m as Map<String, dynamic>),
      ],
    );
  }
}
