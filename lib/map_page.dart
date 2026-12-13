import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'course_labels.dart';
import 'freshness.dart';
import 'invite.dart';
import 'hatch.dart';
import 'lift_direction.dart';
import 'lifecycle_polling.dart';
import 'lift_labels.dart';
import 'map_legend.dart';
import 'map_style_tuning.dart';
import 'member_markers.dart';
import 'models.dart';
import 'pistes.dart';
import 'resorts.dart';
import 'send_decision.dart';
import 'session_store.dart';
import 'terrain_tiles.dart';

/// Unknown-resort map (plan Q5): opens over central Honshu, then moves
/// to the first member position at [kDegradedMapZoom].
const LatLng kDegradedMapCenter = LatLng(36.2, 138.25);
const double kDegradedMapInitialZoom = 6;
const double kDegradedMapZoom = 14;

/// The live group map: member pins with freshness, piste overlay,
/// meeting pin, canned messages and member management.
class GroupMapPage extends StatefulWidget {
  const GroupMapPage({
    super.key,
    required this.session,
    required this.resort,
    required this.api,
    required this.store,
    required this.onSessionEnded,
    this.devPanelEnabled = kDevPanel,
  });

  final Session session;

  /// Resort whose map, camera bounds and data packs are shown. Null
  /// when the group's resort is unknown to this build (plan Q5): the
  /// page asks the user to update (leave or keep), and shows a degraded
  /// map with no overlay, no hillshade and no camera bounds, centred on
  /// the group's first member position.
  final Resort? resort;

  final MeetupApi api;
  final SessionStore store;
  final VoidCallback onSessionEnded;

  /// Shows the dev style tuning button. Defaults to [kDevPanel] (false
  /// unless built with --dart-define=DEV_PANEL=true); overridable for
  /// tests.
  final bool devPanelEnabled;

  @override
  State<GroupMapPage> createState() => _GroupMapPageState();
}

class _GroupMapPageState extends State<GroupMapPage>
    with WidgetsBindingObserver {
  final MapController _mapController = MapController();

  /// Latest get_state result. A notifier so open bottom sheets (messages,
  /// members) rebuild on every refresh, not only on their own actions.
  final ValueNotifier<GroupState?> _stateNotifier = ValueNotifier(null);
  GroupState? get _state => _stateNotifier.value;
  ResortOverlay _overlay = ResortOverlay.empty;

  /// Advanced-piste hatch, computed once when the overlay loads.
  List<List<LatLng>> _advancedHatch = const [];
  bool _loading = true;

  /// Pseudo-3D terrain (GSI hillshade) overlay. Off by default: on a
  /// real device (2026-12-09) the relief competed with the piste, lift
  /// and pin information, which reverses ADR-010's default-on. The
  /// switch still turns it on.
  bool _pseudo3d = false;

  /// Live style values. Only the dev tuning panel changes them; in
  /// normal builds they stay at the constants' defaults.
  MapStyleTuning _tuning = MapStyleTuning.defaults;

  Timer? _refreshTimer;

  /// Last reported app lifecycle state; gates the get_state poll
  /// ([shouldPollState]).
  AppLifecycleState? _lifecycleState;
  StreamSubscription<Position>? _positionSub;
  PositionFix? _lastSent;

  /// Latest fix not yet sent successfully (cleared after a send).
  PositionFix? _pendingFix;
  double? _pendingAccuracy;

  /// Latest fix received, sent or not. Used to recentre on myself.
  PositionFix? _lastFix;

  /// Last valid direction of travel from a local GPS fix (degrees from
  /// north), for the self marker's arrow. Local only: never sent.
  double? _myHeading;
  bool _sending = false;
  bool _heartbeatRunning = false;

  /// True after a refresh failed, until one succeeds again; keeps the
  /// failure notice to one SnackBar per outage instead of one per tick.
  bool _refreshFailing = false;
  bool _upgradeChecked = false;
  bool _sessionEnded = false;

  Set<String> _seenMessageIds = {};

  /// Unknown-resort mode only: whether the camera has been moved to a
  /// member position yet.
  bool _degradedCentred = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final resort = widget.resort;
    if (resort == null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _showUnknownResortDialog(),
      );
    } else {
      _loadOverlay(resort);
    }
    _lifecycleState = WidgetsBinding.instance.lifecycleState;
    _refresh();
    _startLocation();
    _refreshTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      // Friends' positions only while visible; sending keeps running.
      if (shouldPollState(_lifecycleState)) _refresh();
      _trySend(); // retry a fix that failed to send (e.g. was offline)
      _heartbeat(); // stationary: no new fixes arrive from the stream
    });
  }

  void _loadOverlay(Resort resort) {
    loadResortOverlay(resort).then((overlay) {
      final hatch = advancedHatchLines(
        overlay,
        spacingMeters: _tuning.hatchSpacingMeters,
      );
      if (mounted) {
        setState(() {
          _overlay = overlay;
          _advancedHatch = hatch;
        });
      }
    });
  }

  /// Plan Q5: the group was created at a resort this build cannot show.
  Future<void> _showUnknownResortDialog() async {
    if (!mounted || _sessionEnded) return;
    final leave = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        key: const ValueKey('unknown-resort-dialog'),
        content: const Text('このグループのスキー場はこのアプリでは表示できません。アプリを更新してください'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('このまま使う'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('グループを抜ける'),
          ),
        ],
      ),
    );
    if (leave == true) await _leave();
  }

  /// Unknown-resort mode: there are no resort bounds or centre, so move
  /// the camera to the first member with a position, once.
  void _centreDegradedMap(GroupState state) {
    if (widget.resort != null || _degradedCentred) return;
    for (final m in state.members) {
      final position = m.position;
      if (position == null) continue;
      _degradedCentred = true;
      _mapController.move(position, kDegradedMapZoom);
      return;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    _positionSub?.cancel();
    _mapController.dispose();
    _stateNotifier.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    if (state == AppLifecycleState.resumed) {
      // Polling was paused in the background: catch up immediately.
      _refresh();
      _heartbeat();
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  // ------------------------------------------------------------------
  // State polling
  // ------------------------------------------------------------------

  Future<void> _refresh() async {
    try {
      final state = await widget.api.getState(widget.session.memberToken);
      if (!mounted || _sessionEnded) return;
      _detectChanges(state);
      setState(() {
        _stateNotifier.value = state;
        _loading = false;
      });
      _centreDegradedMap(state);
      _refreshFailing = false;
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      if (e.code == 'invalid_member' || e.code == 'group_expired') {
        await _handleSessionInvalid(e);
        return;
      }
      _reportRefreshFailure(
        e.code == 'bad_response' ? e.friendlyMessage : '更新に失敗しました',
      );
    } catch (e, st) {
      // Never let a refresh fail silently or leave the spinner running.
      debugPrint('get_state refresh failed: $e\n$st');
      if (!mounted) return;
      setState(() => _loading = false);
      _reportRefreshFailure('更新に失敗しました');
    }
  }

  /// Shows [message] once per run of failed refreshes. The previous
  /// state stays on screen; its freshness labels show its age.
  void _reportRefreshFailure(String message) {
    if (_refreshFailing || _sessionEnded) return;
    _refreshFailing = true;
    _snack(message);
  }

  /// SnackBar notices for a newly set meeting pin and for messages
  /// from other members. The first load only seeds the "seen" set.
  void _detectChanges(GroupState next) {
    final prev = _state;
    if (prev == null) {
      _seenMessageIds = {for (final m in next.messages) m.id};
      return;
    }
    final prevPin = prev.meetingPin;
    final nextPin = next.meetingPin;
    if (nextPin != null &&
        (prevPin == null || prevPin.updatedAt != nextPin.updatedAt) &&
        nextPin.setBy != widget.session.memberId) {
      _snack('集合ピンが設定されました');
    } else if (nextPin == null && prevPin != null) {
      _snack('集合ピンが解除されました');
    }
    for (final m in next.messages) {
      if (_seenMessageIds.add(m.id) && m.memberId != widget.session.memberId) {
        _snack('${m.name}：${m.text}');
      }
    }
  }

  Future<void> _handleSessionInvalid(ApiException e) async {
    if (_sessionEnded) return;
    _sessionEnded = true;
    await widget.store.clearSession();
    _closeModals();
    _snack(e.friendlyMessage);
    widget.onSessionEnded();
  }

  /// Pops every dialog and bottom sheet above this page so none is left
  /// floating over HomePage once the session ends. Stops at the first
  /// non-popup route, so the page's own (root) route is never popped.
  void _closeModals() {
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route is! PopupRoute);
  }

  // ------------------------------------------------------------------
  // Location sending
  // ------------------------------------------------------------------

  Future<void> _startLocation() async {
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      _snack('位置情報の許可がないため、自分の位置を共有できません');
      return;
    }
    final LocationSettings settings;
    if (Platform.isAndroid) {
      settings = AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Yukiai',
          notificationText: 'グループに現在地を共有しています',
          // No partial CPU wake lock for the whole session (Gemini
          // review #1): the foreground service and fused provider wake
          // the CPU for each fix without blocking deep sleep between.
          enableWakeLock: false,
        ),
      );
    } else if (Platform.isIOS) {
      settings = AppleSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
        activityType: ActivityType.fitness,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: true,
      );
    } else {
      settings = const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
      );
    }
    _positionSub = Geolocator.getPositionStream(locationSettings: settings)
        .listen(
          _onFix,
          onError: (_) {
            // Transient GPS errors are ignored; the stream retries.
          },
        );
  }

  void _onFix(Position position) {
    // Drop coarse fixes; the last good one stays (and ages) instead.
    if (!isFixAccurateEnough(
      accuracy: position.accuracy,
      hasAccuracy: position.hasAccuracy,
    )) {
      return;
    }
    final fix = PositionFix(
      latitude: position.latitude,
      longitude: position.longitude,
      // H3: the time the fix was taken, not the time it is sent.
      at: fixTimestamp(position.timestamp, DateTime.now()),
    );
    // Ignore a replayed/cached fix that is not newer than the last one.
    if (!isFixNewer(at: fix.at, lastAt: _lastFix?.at)) return;
    _lastFix = fix;
    // Keep the last valid heading when this fix has none (standing still);
    // ignore sub-threshold jitter so not every fix rebuilds the page.
    final heading = validHeading(
      heading: position.heading,
      speed: position.speed,
    );
    if (heading != null && headingChanged(_myHeading, heading) && mounted) {
      setState(() => _myHeading = heading);
    }
    _pendingFix = fix;
    _pendingAccuracy = position.accuracy;
    _trySend();
  }

  Future<void> _trySend() async {
    final fix = _pendingFix;
    if (fix == null || _sending || _sessionEnded) return;
    if (!shouldSendPosition(
      current: fix,
      lastSent: _lastSent,
      now: DateTime.now(),
    )) {
      return;
    }
    _sending = true;
    try {
      await widget.api.updatePosition(
        widget.session.memberToken,
        lat: fix.latitude,
        lng: fix.longitude,
        accuracy: _pendingAccuracy ?? 0,
        recordedAt: fix.at,
      );
      _lastSent = fix;
      if (identical(_pendingFix, fix)) _pendingFix = null;
      _maybeAskAlwaysUpgrade();
    } on ApiException catch (e) {
      if (e.code == 'invalid_member' || e.code == 'group_expired') {
        await _handleSessionInvalid(e);
      }
      // Any other failure (offline etc.): keep _pendingFix and retry
      // on the next fix or refresh tick.
    } finally {
      _sending = false;
    }
  }

  /// Stationary heartbeat (H2). With the stream's distance filter a
  /// member who is not moving produces no fixes, so every 5 minutes a
  /// fresh fix is requested and fed through the normal send path. If no
  /// fresh fix can be had, nothing is sent: re-sending the old fix would
  /// carry its old time and be ignored, so the pin ages honestly.
  Future<void> _heartbeat() async {
    if (_pendingFix != null || // the retry path covers an unsent fix
        _sending ||
        _heartbeatRunning ||
        _sessionEnded) {
      return;
    }
    if (!heartbeatDue(lastSent: _lastSent, now: DateTime.now())) return;
    _heartbeatRunning = true;
    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
      if (!mounted || _sessionEnded) return;
      _onFix(position);
    } catch (e) {
      debugPrint('heartbeat fix failed: $e');
    } finally {
      _heartbeatRunning = false;
    }
  }

  /// Once per install, after the first successful position send, ask
  /// (with a rationale) to upgrade location permission to "always".
  /// If declined, the app keeps working with "while in use".
  Future<void> _maybeAskAlwaysUpgrade() async {
    if (_upgradeChecked) return;
    _upgradeChecked = true;
    if (await widget.store.alwaysPromptShown()) return;
    final permission = await Geolocator.checkPermission();
    if (permission != LocationPermission.whileInUse) {
      await widget.store.markAlwaysPromptShown();
      return;
    }
    // Mark before showing so the dialog can never appear twice.
    await widget.store.markAlwaysPromptShown();
    if (!mounted) return;
    final upgrade = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('位置情報を「常に許可」にしませんか'),
        content: const Text(
          'アプリを閉じている間も友達に現在地を共有し続けるには、'
          '位置情報の「常に許可」が必要です。\n'
          '許可しない場合も、アプリを開いている間は共有できます。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('今はしない'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('許可する'),
          ),
        ],
      ),
    );
    if (upgrade == true) {
      await Geolocator.requestPermission();
    }
  }

  // ------------------------------------------------------------------
  // Meeting pin
  // ------------------------------------------------------------------

  Future<void> _onLongPress(TapPosition tapPosition, LatLng point) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('集合ピンを立てますか'),
        content: const Text('この場所がグループ全員の集合場所になります。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('立てる'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.setMeetingPin(
        widget.session.memberToken,
        lat: point.latitude,
        lng: point.longitude,
      );
      await _refresh();
    } on ApiException catch (e) {
      _snack(e.friendlyMessage);
    }
  }

  Future<void> _onMeetingPinTap() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('集合ピン'),
        content: const Text('集合ピンを解除しますか？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('閉じる'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('解除する'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.clearMeetingPin(widget.session.memberToken);
      await _refresh();
    } on ApiException catch (e) {
      _snack(e.friendlyMessage);
    }
  }

  // ------------------------------------------------------------------
  // Panels
  // ------------------------------------------------------------------

  String _hhmm(DateTime t) {
    final local = t.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  Future<void> _showMessagesPanel() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        return ValueListenableBuilder<GroupState?>(
          valueListenable: _stateNotifier,
          builder: (context, state, _) {
            final messages = state?.messages ?? const <GroupMessage>[];
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('定型文', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (messages.isEmpty)
                      const Text('まだメッセージはありません')
                    else
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: messages.length,
                          itemBuilder: (context, i) {
                            final m = messages[i];
                            return ListTile(
                              dense: true,
                              title: Text('${m.name}：${m.text}'),
                              trailing: Text(_hhmm(m.createdAt)),
                            );
                          },
                        ),
                      ),
                    const Divider(),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final entry in kCannedMessages.entries)
                          if (entry.key == 6)
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.red,
                              ),
                              onPressed: () => _sendCanned(entry.key),
                              icon: const Icon(Icons.campaign),
                              label: Text(entry.value),
                            )
                          else
                            OutlinedButton(
                              onPressed: () => _sendCanned(entry.key),
                              child: Text(entry.value),
                            ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _sendCanned(int code) async {
    try {
      await widget.api.sendMessage(widget.session.memberToken, code);
      await _refresh();
    } on ApiException catch (e) {
      _snack(e.friendlyMessage);
    }
  }

  Future<void> _showMembersPanel() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        return ValueListenableBuilder<GroupState?>(
          valueListenable: _stateNotifier,
          builder: (context, state, _) {
            final now = DateTime.now();
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'メンバー',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (state != null) ...[
                      const SizedBox(height: 4),
                      Text('グループ終了：${_hhmm(state.expiresAt)}'),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: SelectableText(
                              '招待コード：${state.groupToken}',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.copy),
                            tooltip: '招待コードをコピー',
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(
                                  text: inviteCopyText(
                                    state.groupToken,
                                    resortName: widget.resort?.shortName,
                                  ),
                                ),
                              );
                              if (sheetContext.mounted) {
                                ScaffoldMessenger.of(sheetContext).showSnackBar(
                                  const SnackBar(
                                    content: Text('招待コードをコピーしました'),
                                  ),
                                );
                              }
                            },
                          ),
                        ],
                      ),
                      const Divider(),
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: state.members.length,
                          itemBuilder: (context, i) {
                            final m = state.members[i];
                            final isMe = m.memberId == state.myMemberId;
                            final freshness = m.hasPosition
                                ? (freshnessTier(m.updatedAt!, now) ==
                                          FreshnessTier.stale
                                      ? staleLabel(m.updatedAt!, now)
                                      : freshnessLabel(m.updatedAt!, now))
                                : '位置未取得';
                            return ListTile(
                              title: Text(
                                '${m.name}${isMe ? '（自分）' : ''}'
                                '${m.isHost ? '・ホスト' : ''}',
                              ),
                              subtitle: Text(freshness),
                              trailing: (state.iAmHost && !isMe)
                                  ? IconButton(
                                      icon: const Icon(Icons.person_remove),
                                      tooltip: 'メンバーを外す',
                                      onPressed: () => _removeMember(m),
                                    )
                                  : null,
                            );
                          },
                        ),
                      ),
                    ],
                    const Divider(),
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: _leaveGroup,
                          icon: const Icon(Icons.exit_to_app),
                          label: const Text('グループを抜ける'),
                        ),
                        const SizedBox(width: 12),
                        if (state?.iAmHost ?? false)
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.red,
                            ),
                            onPressed: _endGroup,
                            icon: const Icon(Icons.delete_forever),
                            label: const Text('グループを終了'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _removeMember(MemberState member) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('メンバーを外しますか'),
        content: Text('${member.name} をグループから外します。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('外す'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.removeMember(
        widget.session.memberToken,
        member.memberId,
      );
      await _refresh();
    } on ApiException catch (e) {
      _snack(e.friendlyMessage);
    }
  }

  Future<void> _leaveGroup() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('グループを抜けますか'),
        content: const Text('再度参加するには招待コードが必要です。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('抜ける'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _leave();
  }

  /// Leaves the group (locally regardless of the server result).
  Future<void> _leave() async {
    try {
      await widget.api.leaveGroup(widget.session.memberToken);
    } on ApiException {
      // Leaving locally regardless of the server result.
    }
    if (_sessionEnded) return;
    _sessionEnded = true;
    await widget.store.clearSession();
    _closeModals();
    widget.onSessionEnded();
  }

  Future<void> _endGroup() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('グループを終了しますか'),
        content: const Text('全員のグループが終了します。この操作は取り消せません。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('終了する'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.endGroup(widget.session.memberToken);
    } on ApiException catch (e) {
      _snack(e.friendlyMessage);
      return;
    }
    if (_sessionEnded) return;
    _sessionEnded = true;
    await widget.store.clearSession();
    _closeModals();
    widget.onSessionEnded();
  }

  // ------------------------------------------------------------------
  // Dev style tuning (only reachable when widget.devPanelEnabled)
  // ------------------------------------------------------------------

  void _setTuning(MapStyleTuning next) {
    setState(() {
      if (next.hatchSpacingMeters != _tuning.hatchSpacingMeters) {
        _advancedHatch = advancedHatchLines(
          _overlay,
          spacingMeters: next.hatchSpacingMeters,
        );
      }
      _tuning = next;
    });
  }

  Future<void> _showTuningPanel() async {
    await showModalBottomSheet<void>(
      context: context,
      // Keep the map undimmed so changes can be judged while tuning.
      barrierColor: Colors.transparent,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => MapStyleTuningPanel(
          value: _tuning,
          onChanged: (next) {
            _setTuning(next);
            setSheetState(() {});
          },
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // Build
  // ------------------------------------------------------------------

  void _recenterOnMe() {
    final myPosition = _state?.me?.position ?? _lastFix?.latLng;
    if (myPosition == null) {
      _snack('まだ自分の位置が取得できていません');
      return;
    }
    _mapController.move(myPosition, 15);
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final state = _state;
    final pin = state?.meetingPin;
    final resort = widget.resort;
    final hillshade = resort?.hillshade;
    return Scaffold(
      appBar: AppBar(
        title: const Text('合流マップ'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '更新',
            onPressed: _refresh,
          ),
        ],
      ),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: resort == null
                // Unknown resort (plan Q5): no bounds; recentred on the
                // first member position once get_state answers.
                ? MapOptions(
                    // White, not flutter_map's default grey, so base
                    // tiles that fail to load offline blend into the
                    // near-white GSI blank map (ADR-012).
                    backgroundColor: Colors.white,
                    initialCenter: kDegradedMapCenter,
                    initialZoom: kDegradedMapInitialZoom,
                    onLongPress: _onLongPress,
                  )
                : MapOptions(
                    backgroundColor: Colors.white,
                    // ADR-009: camera held inside the resort's bounds.
                    initialCenter: resort.center,
                    initialZoom: resort.initialZoom,
                    minZoom: resort.minZoom,
                    cameraConstraint: CameraConstraint.containCenter(
                      bounds: resort.cameraBounds,
                    ),
                    onLongPress: _onLongPress,
                  ),
            children: [
              TileLayer(
                // GSI blank map (白地図, ADR-012). GSI serves it only
                // for z5-14; above that the z14 tiles are upscaled,
                // which is acceptable for this near-white base.
                urlTemplate: 'https://cyberjapandata.gsi.go.jp/xyz/blank/{z}/{x}/{y}.png',
                maxNativeZoom: 14,
                userAgentPackageName: 'ski.yukiai.app',
              ),
              if (_pseudo3d && hillshade != null)
                TileLayer(
                  // Bundled GSI hillshade tiles (offline). The source
                  // tiles are opaque, so blend them over the base map
                  // at reduced strength so relief stays a hint;
                  // outside the bundled pack the provider serves
                  // transparent tiles and the plain 2D map shows.
                  tileProvider: BundledHillshadeTileProvider(hillshade),
                  minNativeZoom: hillshade.minZoom,
                  maxNativeZoom: hillshade.maxZoom,
                  tileBuilder: (context, tileWidget, tile) => Opacity(
                    opacity: _tuning.hillshadeOpacity,
                    child: tileWidget,
                  ),
                ),
              if (_overlay.areas.isNotEmpty)
                // No hit handling, so long-press for the meeting pin
                // works everywhere, including on piste areas.
                PolygonLayer(
                  polygons: [
                    for (final area in _overlay.areas)
                      for (var i = 0; i < area.outers.length; i++)
                        Polygon(
                          points: area.outers[i],
                          holePointsList: area.holes[i].isEmpty
                              ? null
                              : area.holes[i],
                          color: _tuning.areaFill(area),
                          borderStrokeWidth: 0,
                        ),
                  ],
                ),
              // Advanced-piste hatch: above the fills, below the lifts.
              // No hit handling, so long-press still places the pin.
              if (_advancedHatch.isNotEmpty)
                PolylineLayer(
                  polylines: [
                    for (final segment in _advancedHatch)
                      Polyline(
                        points: segment,
                        color: _tuning.hatchColor,
                        strokeWidth: kHatchStrokeWidth,
                      ),
                  ],
                ),
              // Lifts: all white casings first, then all dark cores, so a
              // casing never covers another lift's core; then uphill
              // chevrons (zoom >= 15 only); then bottom-station dots, then
              // top-station arrowheads (above the dots, so at transfer
              // stations the arrival arrow points into the next lift's
              // boarding dot). No hit handling (as for the polygons), so
              // long-press for the meeting pin still works on lifts.
              if (_overlay.lifts.isNotEmpty)
                PolylineLayer(
                  polylines: [
                    for (final lift in _overlay.lifts)
                      Polyline(
                        points: lift.points,
                        color: LiftLine.casingColor,
                        strokeWidth: LiftLine.casingWidth,
                      ),
                    for (final lift in _overlay.lifts)
                      Polyline(
                        points: lift.points,
                        color: LiftLine.coreColor,
                        strokeWidth: LiftLine.coreWidth,
                      ),
                  ],
                ),
              if (_overlay.lifts.isNotEmpty)
                LiftDirectionLayer.chevrons(lifts: _overlay.lifts),
              if (_overlay.lifts.isNotEmpty)
                CircleLayer(
                  circles: [
                    for (final station in liftBottomStationPoints(_overlay))
                      CircleMarker(
                        point: station,
                        radius: LiftLine.stationRadius,
                        color: LiftLine.stationColor,
                        borderColor: LiftLine.stationBorderColor,
                        borderStrokeWidth: LiftLine.stationBorderWidth,
                      ),
                  ],
                ),
              if (_overlay.lifts.isNotEmpty)
                LiftDirectionLayer.arrowheads(lifts: _overlay.lifts),
              // Course names: zoom >= 15 only, overlap-free and clear of
              // the lift labels (lifts win); below the pins and ignoring
              // pointers (see lib/course_labels.dart).
              if (_overlay.courseLabels.isNotEmpty)
                CourseLabelLayer(
                  courses: _overlay.courseLabels,
                  lifts: _overlay.lifts,
                  liftFontSize: _tuning.liftLabelFontSize,
                ),
              // Lift names: zoom-gated and overlap-free; below the pins
              // and ignoring pointers (see lib/lift_labels.dart).
              if (_overlay.lifts.isNotEmpty)
                LiftLabelLayer(
                  lifts: _overlay.lifts,
                  fontSize: _tuning.liftLabelFontSize,
                ),
              if (state != null)
                MarkerLayer(
                  markers: [
                    for (final member in state.members)
                      if (member.hasPosition)
                        // Centre-aligned: the symbol's centre is the
                        // member's coordinate (see member_markers.dart).
                        Marker(
                          point: member.position!,
                          width: kMemberMarkerWidth,
                          height: kMemberMarkerHeight,
                          child: member.memberId == state.myMemberId
                              ? SelfMarker(
                                  name: member.name,
                                  updatedAt: member.updatedAt!,
                                  now: now,
                                  headingDegrees: _myHeading,
                                )
                              : FriendMarker(
                                  name: member.name,
                                  updatedAt: member.updatedAt!,
                                  now: now,
                                ),
                        ),
                  ],
                ),
              if (pin != null)
                MarkerLayer(
                  markers: [
                    Marker(
                      point: pin.position,
                      width: 72,
                      height: 72,
                      alignment: Alignment.topCenter,
                      child: GestureDetector(
                        onTap: _onMeetingPinTap,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.red.withValues(alpha: 0.9),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                '集合',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const Icon(Icons.flag, color: Colors.red, size: 36),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
          Positioned(
            top: 12,
            left: 12,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // No pseudo-3D toggle for a resort without a hillshade
                // pack.
                if (hillshade != null) ...[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.terrain, size: 20),
                          const SizedBox(width: 6),
                          const Text('疑似3D'),
                          Switch(
                            value: _pseudo3d,
                            onChanged: (value) =>
                                setState(() => _pseudo3d = value),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                // Always visible: difficulty colours mean nothing without
                // a key (2026-12-10 device feedback). Left inset matches
                // the Card's default 4dp margin.
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: PisteLegend(tuning: _tuning),
                ),
                if (widget.devPanelEnabled) ...[
                  const SizedBox(height: 8),
                  IconButton.filledTonal(
                    key: const ValueKey('dev-tuning-button'),
                    icon: const Icon(Icons.tune),
                    tooltip: 'Style tuning (dev)',
                    onPressed: _showTuningPanel,
                  ),
                ],
              ],
            ),
          ),
          const Positioned(
            left: 8,
            bottom: 8,
            child: ColoredBox(
              color: Color(0xB3FFFFFF),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Text(
                  // Base map and hillshade: GSI. Pistes and lifts: OSM
                  // (tool/fetch_pistes.py).
                  '出典：地理院タイル（国土地理院） / コース・リフト © OpenStreetMap contributors',
                  style: TextStyle(fontSize: 10, color: Color(0xFF444444)),
                ),
              ),
            ),
          ),
          if (_loading)
            const Positioned(
              top: 12,
              right: 12,
              child: CircularProgressIndicator(),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _recenterOnMe,
        tooltip: '自分の位置へ',
        child: const Icon(Icons.my_location),
      ),
      bottomNavigationBar: BottomAppBar(
        child: Row(
          children: [
            Expanded(
              child: TextButton.icon(
                onPressed: _showMessagesPanel,
                icon: const Icon(Icons.chat_bubble_outline),
                label: const Text('定型文'),
              ),
            ),
            Expanded(
              child: TextButton.icon(
                onPressed: _showMembersPanel,
                icon: const Icon(Icons.people_outline),
                label: const Text('メンバー'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
