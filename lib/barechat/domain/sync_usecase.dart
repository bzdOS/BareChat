// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_SYNC_USECASE
/// purpose: Manages Matrix sync lifecycle — start, stop, error handling, notifications.
/// Extracted from barechat_backend.dart to separate sync orchestration from backend init.
/// END_SYNC_USECASE

import 'package:barechat/barechat/app/notification_target.dart';
import 'package:barechat/barechat/app/app_dirs.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/shown_notifications.dart';
import 'package:barechat/barechat/diag_trace.dart';
import 'package:barechat/barechat/domain/chat_list_core_input.dart';
import 'package:barechat/barechat/domain/chat_list_event_sink.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/notification_decision.dart';
import 'package:barechat/barechat/domain/notification_strings.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/domain/startup_progress.dart';
import 'package:barechat/barechat/domain/sync_core_state.dart';
import 'package:barechat/barechat/features/conversation_shortcuts.dart';
import 'package:barechat/barechat/features/media_autosave.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_app_badger/flutter_app_badger.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Darwin (iOS/macOS) notification category id for quick actions (Reply /
/// Mark as read, #228/#250/#294). Must match
/// `PushUseCase.kMessageNotificationCategoryId` — not imported directly to
/// avoid a domain→app import cycle (push_usecase.dart already imports
/// barechat_backend.dart, which imports this file).
const String _kMessageNotificationCategoryId = kNotificationMessageCategoryId;

/// Android/Darwin group key so all of BareChat's room notifications
/// collapse/expand together in the tray (#61/#617/#242/#2763).
const String _kNotificationGroupKey = 'chat.barechat.messages';

/// Fixed id for the Android group-summary notification (never a valid
/// `roomId.hashCode` collision target in practice — distinct id space).
const int _kGroupSummaryId = 0x62435347; // 'bCSG'
/// Cap on how many messages an expandable per-room notification shows before
/// the oldest lines roll off (#61/#617/#242/#2763).
const int _kMaxInboxLines = 8;

/// SharedPreferences key for [SyncUseCase._knownLatestEvents]'s persisted
/// form (REQ-PUSH-016, #1920/#1985/#2197). Without this, a full app restart
/// forgets which events were already notified, so the very first poll after
/// re-opening the app can re-show a notification for a message the user
/// already saw and dismissed last session — exactly the duplicate the
/// requirement asks to prevent.
const String _kKnownLatestEventsPrefsKey = 'known_latest_notified_events';

/// One accumulated, not-yet-shown message for a room's notification —
/// REQ-PLAT-031 needs the sender attributed separately from the display
/// text (rather than one pre-formatted "sender: body" string) to build a
/// real Android `Person` per message for MessagingStyle notifications,
/// which is what Android renders inside a Priority Conversation/bubble's
/// content view.
typedef _PendingMessage = ({
  String? eventId,
  String body,
  String senderId,
  String senderName,
  String text,
  DateTime timestamp,
});

/// purpose: Sync lifecycle manager. Emits room updates and error events.
/// Uses the non-blocking Rust-side background sync loop: syncStart() spawns a
/// tokio task in Rust, syncPoll() reads its latest result — the Dart UI never
/// blocks on a long-running FFI call.
///
/// Incremental batches are merged into [RoomStore]; [rooms] is the merged list.
/// Restart-path ordering diagnostics: one line per room (at most 40) giving the
/// last 6 characters of the room id, the sort inputs and whether a preview
/// exists. No user ids, names or message bodies. Format:
/// `BCSORT <stage> <idsuffix> let=<latestEventTime> join=<joinedAtTime> ev=<null|set>`
@visibleForTesting
List<String> restartSortLines(String stage, List<BCRoom> rooms) {
  final out = <String>[];
  for (final r in rooms.take(40)) {
    final sfx = r.id.length > 6 ? r.id.substring(r.id.length - 6) : r.id;
    final ev = r.latestEvent == null ? 'null' : 'set';
    out.add(
      'BCSORT $stage $sfx let=${r.latestEventTime} '
      'join=${r.joinedAtTime} ev=$ev',
    );
  }
  return out;
}

class SyncUseCase {
  bool _firstMergeLogged = false;

  /// purpose: print the restart-path order without costing a frame: a copy is
  /// sorted by [BCRoom.sortTime] here. The core's order is not asked for, as
  /// that is a synchronous call on the UI thread in the middle of a switch.
  void _logRestartSort(String stage, List<BCRoom> rooms) {
    final ordered = [...rooms]
      ..sort((a, b) => b.sortTime.compareTo(a.sortTime));
    for (final l in restartSortLines(stage, ordered)) {
      debugPrint(l);
    }
  }

  /// purpose: Initial-sync guard, set only by an explicit login (or
  /// post-wipe) start via [start]'s `fromLogin`. The first non-null sync
  /// batch after that is history, not news: its latest events are recorded
  /// as already seen but raise no notification and no group summary, then
  /// the flag clears. Rule: the signal is the login itself, not an empty
  /// [_knownLatestEvents] and not origin_server_ts (clock skew can drop real
  /// messages). A cold start without the flag behaves as before (REQ-PUSH-016).
  bool _initialSyncPending = false;

  /// After the first login batch the backlog may keep arriving in further
  /// batches (rooms trickle in). Until a caught-up (empty, non-null) batch
  /// arrives, a room never seen in this session is still backlog and stays
  /// silent; a room already seen in the first batch notifies normally.
  bool _loginBacklogOpen = false;
  final MatrixBackend _backend;

  /// REQ-PLAT-034: the app's one real notification-response handler
  /// (Reply/Mark-as-read quick actions + taps, `PushUseCase.
  /// handleNotificationResponse`) — threaded in from [BareChatBackend]
  /// rather than left null here. See [initNotifications]'s doc comment for
  /// why omitting this used to be a real, reachable bug (account switching
  /// silently nulled out the reply callback) and why every `.initialize()`
  /// call on the shared plugin singleton must now pass the *same* value.
  final void Function(NotificationResponse)? _onNotificationResponse;

  /// REQ-AUTH-004/REQ-PUSH-008: non-null only for a background (non-active)
  /// account's SyncUseCase — see [BackgroundAccountSession]. The active
  /// account's own SyncUseCase (constructed by `BareChatBackend.init` with
  /// no accountKey) keeps the exact fixed group key/summary id/badge
  /// behavior this class always had, so the common single-account case is
  /// byte-for-byte unchanged. A non-null key namespaces the Android/iOS
  /// notification group so two concurrently-syncing accounts' room
  /// notifications don't collapse into (and overwrite) the same cross-room
  /// summary notification, and opts this instance out of updating the
  /// shared OS launcher badge (see [_updatesBadge]'s doc comment).
  final String? _accountKey;
  late final RoomStore store = RoomStore(
    ownUserId: () {
      try {
        return _backend.userId;
      } catch (_) {
        // A backend not signed in (or a bare fake) has no own user.
        return null;
      }
    },
  );

  /// When a poll last emitted, and the longest a round that changed nothing
  /// goes unemitted.
  int _lastEmitMs = 0;
  static const quietEmitHeartbeat = Duration(seconds: 25);
  bool _started = false;
  // Bumped by [stop] (and so by [start]): a poll already in flight when it
  // changes belongs to a dead loop and must not reschedule itself.
  int _loopGen = 0;
  int _consecutiveErrors = 0;
  _ResumeObserver? _resumeObserver;
  bool _pollInFlight = false;
  bool _pollQueued = false;
  Timer? _safetyTimer;

  /// REQ-ROOM-032 (#2892): room ids this instance has already asked the
  /// backend to auto-join, so a slow in-flight `joinRoom` call isn't
  /// re-triggered by the very next poll tick before the membership actually
  /// flips away from `invite` on a later sync. See [_autoAcceptInvites].
  final Set<String> _autoJoiningRoomIds = {};
  FlutterLocalNotificationsPlugin? _notifPlugin;
  final Map<String, String> _knownLatestEvents = {};

  /// Accumulated messages per room since it was last opened/read — feeds
  /// both the expandable notification and (REQ-PLAT-031) the Android
  /// MessagingStyle/Person data Priority Conversations and bubbles render
  /// their preview from. Sender is tracked separately from the message
  /// text (rather than one pre-formatted "sender: body" string, as before)
  /// specifically so it can populate a real `Person` per message.
  final Map<String, List<_PendingMessage>> _pendingMessages = {};

  /// Downloaded room-avatar bytes, keyed by resolved URL (#664).
  final Map<String, Uint8List> _avatarCache = {};

  final _syncController = StreamController<BCSyncResult>.broadcast();
  final _errorController = StreamController<String>.broadcast();
  Stream<BCSyncResult> get onSync => _syncController.stream;
  Stream<String> get onSyncError => _errorController.stream;

  /// REQ-AUTH-013 (hard logout, no requirement of its own): fires once when the server ended the session for good.
  /// Sync is already stopped when it fires.
  final _sessionEndedController = StreamController<BCSessionEnd>.broadcast();
  Stream<BCSessionEnd> get onSessionEnded => _sessionEndedController.stream;
  bool _sessionEndedEmitted = false;

  /// Returns true (after stopping sync and emitting [onSessionEnded] once)
  /// when the backend reports a hard logout.
  Future<bool> _checkSessionEnded() async {
    final Object b = _backend;
    // The core's sync state is authoritative (it says hard or soft); the
    // per-handle flag stays as the fallback for a backend that only has that.
    var end = b is SyncStateSource
        ? (await b.readSyncState()).sessionEnd
        : null;
    if (end == null &&
        ((b is SessionEndedSource && b.sessionEnded) ||
            (b is StartupProgressSource &&
                (await b.readStartupProgress()).syncState ==
                    'session_ended'))) {
      end = const BCSessionEnd.hard();
    }
    if (end == null) return false;
    if (!_sessionEndedEmitted) {
      _sessionEndedEmitted = true;
      stop();
      _sessionEndedController.add(end);
    }
    return true;
  }

  /// REQ-CALL-002/003: real Matrix VoIP call-signaling events
  /// (m.call.invite/answer/candidates/hangup/reject) noticed in a room's
  /// [BCRoom.newEvents] during a poll. This is how an incoming call ever
  /// gets surfaced to the UI: unlike a normal chat message, there's no
  /// separate "show incoming call" push path — the same sync poll that
  /// already drives room-list updates and notifications is the only place
  /// an `m.call.invite` from someone else is ever seen.
  final _callSignalController = StreamController<BCCallSignal>.broadcast();
  Stream<BCCallSignal> get onCallSignal => _callSignalController.stream;

  List<BCRoom> get rooms => store.rooms;

  /// purpose: Total unread messages across rooms (mirrors the launcher badge
  /// logic) — rooms with new messages, excluding muted ones. Exposed so the
  /// window title can show the count.
  int get unreadCount {
    final app = AppState();
    return store.rooms.fold<int>(0, (sum, r) {
      if (r.hasNewMessages && !app.isMuted(r.id)) return sum + r.unreadCount;
      return sum;
    });
  }

  /// [resolveMxc] resolves an `mxc://` room avatar URL to an https download
  /// URL (mirrors `BareChatBackend.resolveMxc`) — passed in rather than
  /// depending on `BareChatBackend` directly, since this class only knows
  /// the narrower `MatrixBackend` interface. Null on platforms/tests that
  /// don't wire it; avatar-in-notification (#664) then just degrades to no
  /// large icon.
  /// A message older than this is not news on its own: the rooms holding such
  /// are told in one notification with their count. The same for the open
  /// account and for those behind it.
  static const Duration freshFor = Duration(hours: 12);

  final Set<String> _missedRooms = {};

  bool _isMissed(BCEvent ev) =>
      ev.originServerTs > 0 &&
      DateTime.now().millisecondsSinceEpoch - ev.originServerTs >
          freshFor.inMilliseconds;

  Future<void> _showMissed() async {
    try {
      final l10n = await loadNotificationL10n();
      final id = 'missed:${_accountKey ?? _backend.userId}'.hashCode;
      await noteNotificationShown(id);
      await _notifPlugin?.show(
        id: id,
        title: l10n.notificationMissedTitle,
        body: l10n.notificationMissedRooms(_missedRooms.length),
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'messages',
            l10n.messages,
            importance: Importance.defaultImportance,
          ),
          iOS: const DarwinNotificationDetails(),
        ),
      );
    } catch (e) {
      debugPrint('missed messages not announced: $e');
    }
  }

  SyncUseCase(
    this._backend, {
    void Function(NotificationResponse)? onNotificationResponse,
    String? accountKey,
  }) : _onNotificationResponse = onNotificationResponse,
       _accountKey = accountKey {
    // Only a server sync response carries a non-empty nextBatch. Local
    // re-emissions (store seed, optimistic edits) use '' and must not count.
    // Only [hasSynced] of a backend that cannot report the core's sync state
    // reads this; the others use [_readCoreSynced].
    _syncController.stream.listen((r) {
      if (r.nextBatch.isNotEmpty) _hasSynced = true;
    });
  }

  bool _hasSynced = false;
  bool _coreSynced = false;

  /// Reads the core's sync state (a pure read) and latches whether the core
  /// has seen a successful sync answer. Called after each poll.
  Future<void> _readCoreSynced() async {
    final Object b = _backend;
    if (b is! SyncStateSource) return;
    if ((await b.readSyncState()).hasSynced) _coreSynced = true;
  }

  /// True once the core has reported a successful sync answer in this
  /// session; for a backend that cannot report it, once a server sync
  /// response (non-empty nextBatch) has arrived. Local-store seeds and other
  /// local re-emissions do not count. Lets a screen opened after the first
  /// sync agree with the room list.
  bool get hasSynced => _backend is SyncStateSource ? _coreSynced : _hasSynced;

  bool _roomsSeeded = false;

  /// True once [rooms] is the whole list: the rooms of the local store have
  /// been read and the server has answered, so invites are in it too. Until
  /// then a room that is not listed may only be not listed yet.
  bool get roomsListed => _roomsSeeded && hasSynced;

  /// True while the latest poll threw: the sync is failing right now (no
  /// poll has answered since the last error). A screen opened after the
  /// first sync reads this together with [hasSynced] to start as offline or
  /// online without waiting for an emission it missed, because [onSync] and
  /// [onSyncError] are broadcast streams and a late listener never sees what
  /// went out before it subscribed.
  bool get pollFailing => _consecutiveErrors > 0;

  /// REQ-PLAT-034 regression coverage: exposes the callback
  /// [initNotifications] would hand to `.initialize()`, without needing to
  /// actually drive the platform channel (impossible in the unit-test
  /// sandbox — see this file's own tests' doc comments on why `.initialize()`
  /// itself can't be observed directly). Lets a test prove a *later*
  /// [SyncUseCase] construction (e.g. the one `BareChatBackend.init()`
  /// builds on every account switch) was handed the real handler rather
  /// than silently defaulting to null.
  @visibleForTesting
  void Function(NotificationResponse)? get debugOnNotificationResponse =>
      _onNotificationResponse;

  /// Effective Android/iOS notification group key for this instance — see
  /// [_accountKey]'s doc comment.
  String get _groupKey => _accountKey == null
      ? _kNotificationGroupKey
      : '$_kNotificationGroupKey:$_accountKey';

  /// Effective Android group-summary notification id for this instance —
  /// distinct per account so two concurrently-syncing accounts' summaries
  /// never overwrite each other (see [_accountKey]'s doc comment).
  int get _groupSummaryId => _accountKey == null
      ? _kGroupSummaryId
      : _kGroupSummaryId ^ _accountKey.hashCode;

  /// Only the active/foreground account's SyncUseCase (accountKey == null)
  /// updates the shared OS launcher badge. With multiple concurrent
  /// SyncUseCase instances (one per signed-in account, see
  /// AccountManager/BackgroundAccountSession), letting every one of them
  /// independently call the badge API would make the badge flicker between
  /// whichever account's poll happened to run last instead of showing a
  /// stable count. A true cross-account total is real future work (see
  /// this session's REQ-PUSH-008 audit gap) — this just keeps today's
  /// single-account-accurate badge from regressing into something actively
  /// wrong once background accounts start polling too.
  bool get _updatesBadge => _accountKey == null;

  /// purpose: Initialize local notifications plugin.
  ///
  /// REQ-PLAT-034 (real, reachable bug found and fixed): `.initialize()` on
  /// `FlutterLocalNotificationsPlugin()` is not per-instance state — the
  /// class's factory constructor always returns the same process-wide
  /// singleton (flutter_local_notifications-22.2.0's
  /// `flutter_local_notifications_plugin.dart:26`), and its Android/Darwin
  /// platform implementation unconditionally overwrites the stored
  /// response-callback field on every call
  /// (`platform_flutter_local_notifications.dart:942` et al.), even to
  /// `null` if the caller omits it. This method used to omit the callback
  /// entirely, relying on `PushUseCase.init()` (lib/barechat/app/
  /// push_usecase.dart) — which supplies the real
  /// `handleNotificationResponse`, the only place a tapped reply action's
  /// text actually becomes a sent Matrix message — to always run *after*
  /// it and "win". That held for cold-start-then-login, but not for
  /// account switching: `AccountManager.switchTo` (reachable from the
  /// "Switch account" swap-icon button in chat_list.dart's app bar, and
  /// from user_settings.dart) calls `BareChatBackend.init()` again, which
  /// constructs a *new* `SyncUseCase` and re-awaits [initNotifications] —
  /// this always runs *after* `PushUseCase.init()` already registered the
  /// real callback (switching accounts is only reachable once already
  /// logged in and past the room list, i.e. after `push.init()` ran), so
  /// every account switch used to silently null out the reply/mark-read
  /// callback for the rest of the process — a typed reply would vanish
  /// with no visible error. Fixed by threading the real handler in from
  /// [BareChatBackend] ([_onNotificationResponse], sourced from
  /// `BareChatBackend.notificationResponseHandler`, set once by
  /// `PushUseCase.init()` and never cleared) so every `.initialize()` call
  /// — including ones from later account switches — passes the same real
  /// callback, rather than depending on call order.
  Future<void> initNotifications() async {
    diagTrace('N1 notif plugin initialize start');
    _notifPlugin = FlutterLocalNotificationsPlugin();
    final initStrings = await loadNotificationInitStrings();
    final darwinCategories = initStrings.categories;
    try {
      await _notifPlugin!.initialize(
        settings: InitializationSettings(
          android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: quietDarwinInitializationSettings(darwinCategories),
          linux: LinuxInitializationSettings(
            defaultActionName: initStrings.openApp,
          ),
          // #2590: without macOS-specific settings, initialize() throws on
          // macOS ("macOS settings must be set when targeting macOS
          // platform") and the catch below swallowed it silently — no local
          // notification of any kind could ever show on macOS.
          macOS: quietDarwinInitializationSettings(darwinCategories),
        ),
        onDidReceiveNotificationResponse: _onNotificationResponse,
      );
      diagTrace('N2 notif plugin initialize returned');
    } catch (e) {
      diagTrace('N2 notif plugin initialize ERROR $e');
      // Notifications are best-effort on desktop — never crash the app.
      _notifPlugin = null;
    }
    // REQ-PUSH-016: restore the previous session's "already notified" cache
    // before sync (and so _poll) ever runs — see [_loadKnownLatestEvents]'s
    // own doc comment.
    await _loadKnownLatestEvents();
  }

  /// purpose: Restore [_knownLatestEvents] from disk (REQ-PUSH-016) so a
  /// fresh app start doesn't treat every room's already-seen latest event as
  /// new. Always awaited from [initNotifications], which itself is awaited
  /// by `BareChatBackend.init()` before anything can call [start] — so this
  /// completes before the first [_poll] ever runs. Best-effort: any failure
  /// (corrupt/missing prefs entry) just means starting with an empty cache,
  /// same as before this fix — never worse than the pre-existing behavior.
  Future<void> _loadKnownLatestEvents() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kKnownLatestEventsPrefsKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        for (final entry in decoded.entries) {
          final key = entry.key;
          final value = entry.value;
          if (key is String && value is String) _knownLatestEvents[key] = value;
        }
      }
    } catch (_) {
      // Best-effort — see doc comment above.
    }
  }

  /// purpose: Tail of the serial notification chain (REQ-PUSH-031); each
  /// batch of candidates runs after the previous one finished.
  Future<void> _notifyChain = Future.value();

  /// Test-only: completes when all queued notification work has finished.
  @visibleForTesting
  Future<void> get notificationsIdleForTest => _notifyChain;

  /// purpose: REQ-PUSH-031 - after the sync result is on screen, run the
  /// push-rule check and show the notification for each candidate, then
  /// The known-latest-event cache is persisted by [_poll], not here.
  /// input: candidates: (room, event) pairs that passed the synchronous
  /// suppress checks; gen: the poll-loop generation they belong to.
  /// output: a future that never throws; failures are logged.
  /// sideEffects: network (push rules, avatar fetch), posts notifications.
  Future<void> _runNotifications(
    List<(BCRoom, BCEvent)> candidates,
    int gen,
  ) async {
    try {
      var missed = false;
      for (final (room, ev) in candidates) {
        try {
          if (gen != _loopGen) break;
          final notify = await shouldNotifyRoomEvent(
            _backend,
            room.id,
            eventId: ev.id,
            highlight: ev.highlight,
            isDirect: room.isDirectChat,
            isNotice: ev.messageType == 'm.notice',
          );
          if (!notify || gen != _loopGen) continue;
          if (_isMissed(ev)) {
            if (_missedRooms.add(room.id)) missed = true;
            continue;
          }
          await _showRoomNotification(room, ev);
        } catch (e) {
          debugPrint('notification failed for ${room.id}: $e');
        }
      }
      if (missed && gen == _loopGen) await _showMissed();
    } catch (e) {
      debugPrint('notification batch failed: $e');
    }
  }

  /// The shortest time between two writes of the known-latest cache.
  static const Duration knownLatestWriteGap = Duration(seconds: 2);
  Timer? _knownWriteGap;
  bool _knownUnwritten = false;

  /// purpose: Persist [_knownLatestEvents] (REQ-PUSH-016) so the "already
  /// notified" cache survives a full app restart — awaited from [_poll]
  /// after the emit whenever a room's entry changed. The first change after a
  /// quiet time is written at once; later ones inside [knownLatestWriteGap]
  /// are written together when it ends, on [stop] and when the app leaves the
  /// foreground. On desktop a preferences write rewrites the whole file on the
  /// UI thread, so one per message stalls it under a busy stream.
  Future<void> _persistKnownLatestEvents() async {
    if (_knownWriteGap != null) {
      _knownUnwritten = true;
      return;
    }
    _knownWriteGap = Timer(knownLatestWriteGap, () {
      _knownWriteGap = null;
      _flushKnownLatestEvents();
    });
    await _writeKnownLatestEvents();
  }

  /// purpose: Write the changes [_persistKnownLatestEvents] is still holding.
  void _flushKnownLatestEvents() {
    if (!_knownUnwritten) return;
    _knownUnwritten = false;
    unawaited(_persistKnownLatestEvents());
  }

  /// purpose: One write of [_knownLatestEvents]. Best-effort: a failed write
  /// just means the next restart might re-show one notification.
  Future<void> _writeKnownLatestEvents() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kKnownLatestEventsPrefsKey,
        jsonEncode(_knownLatestEvents),
      );
    } catch (_) {
      // Best-effort — see doc comment above.
    }
  }

  /// True between [start] and [stop]: a sync loop is already running.
  bool get isRunning => _started;

  /// purpose: Start sync loop. Resets state.
  void start({bool fromLogin = false}) {
    stop();
    _initialSyncPending = fromLogin;
    _loginBacklogOpen = false;
    _started = true;
    _consecutiveErrors = 0;
    _pollInFlight = false;
    _pollQueued = false;
    // REQ-MISC-024: seed the room list from the local store BEFORE the first
    // sync response can arrive, so a relaunch after process death shows the
    // rooms immediately instead of an empty chat list. Deliberately not
    // awaited — a slow store read must never delay starting the sync loop.
    unawaited(_seedRoomsFromLocalStore());
    // Kick off the Rust-side background sync; results arrive via a Rust wake
    // callback (NativeCallable.listener) when the backend can push one.
    if (_backend is SyncWakeSource) {
      (_backend as SyncWakeSource).setSyncWakeListener(_onSyncWake);
    }
    unawaited(_backend.syncStart().then((_) {}, onError: (_) {}));
    _kickPoll();
    _observeLifecycle();
  }

  void _onSyncWake() {
    if (!_started) return;
    _kickPoll();
  }

  void _kickPoll() {
    if (!_started) return;
    if (_pollInFlight) {
      _pollQueued = true;
      return;
    }
    unawaited(_drainPoll());
  }

  Future<void> _drainPoll() async {
    _pollInFlight = true;
    try {
      do {
        _pollQueued = false;
        await _poll();
      } while (_pollQueued && _started);
    } finally {
      _pollInFlight = false;
      // Safety net: if a wake signal was missed or the core lacks wake
      // support, keep draining at a low rate so sync never stalls. One timer
      // at a time, cancelled by [stop], so none outlives the widget tree.
      if (_started && !_pollQueued) {
        _safetyTimer?.cancel();
        _safetyTimer = Timer(const Duration(seconds: 2), () {
          if (_started) _kickPoll();
        });
      }
    }
  }

  /// Android freezes the process while the app is in the background, so the
  /// sockets the native long-poll was holding die silently and every retry
  /// after the freeze fails until the native loop's own backoff (up to a
  /// minute) has run out. The network is fine the moment the app is back, so
  /// on `resumed` drop the stale loop, start a fresh native one and poll now
  /// instead of waiting. Only a real `paused` counts (see [_ResumeObserver]);
  /// a focus change does not.
  void _observeLifecycle() {
    if (_resumeObserver != null) return;
    try {
      final observer = _ResumeObserver(resumeNow, () {
        if (!_knownUnwritten) return;
        _knownUnwritten = false;
        unawaited(_writeKnownLatestEvents());
      });
      WidgetsBinding.instance.addObserver(observer);
      _resumeObserver = observer;
    } catch (_) {
      // No binding in a headless context: nothing can send lifecycle events.
    }
  }

  void _stopObservingLifecycle() {
    final observer = _resumeObserver;
    _resumeObserver = null;
    if (observer == null) return;
    try {
      WidgetsBinding.instance.removeObserver(observer);
    } catch (_) {}
  }

  /// purpose: Resume syncing immediately after the app returns to the
  /// foreground: reset the failure backoff, restart the native loop (which
  /// aborts any request stuck on a dead socket) and poll without delay.
  void resumeNow() {
    if (!_started) return;
    _consecutiveErrors = 0;
    unawaited(_backend.syncStart().then((_) {}, onError: (_) {}));
    _kickPoll();
  }

  /// REQ-MISC-024: restore the joined-room list from the on-disk store.
  ///
  /// Before this, [store] was populated from exactly one place — a sync poll
  /// result (see [_poll]'s `store.merge(result.rooms)`). So after the process
  /// died, the chat list stayed empty until a sync round trip completed, even
  /// though every joined room was already on disk. `barechat_get_rooms` reads
  /// matrix-sdk's own `client.joined_rooms()`, which is backed by the
  /// persisted state store, so this needs no network at all.
  ///
  /// That FFI call, its Dart binding and a [BareChatBackend] forwarder all
  /// already existed — with no caller anywhere. `scripts/check_backend_reachability.py`
  /// now fails CI on that shape, because every other FFI checker in this
  /// project passed while this bug was live.
  ///
  /// Only adds rooms [store] does not hold yet ([RoomStore.addMissing]): if a
  /// sync result has already landed by the time this resolves, that data is
  /// strictly fresher (it carries this tick's `newEvents`, unread counts and
  /// memberships) and must win, but it lists only the rooms that changed, so
  /// the rest still come from here. That keeps this a cold-start path which
  /// cannot perturb live sync behaviour. Best-effort: on failure the caller
  /// simply gets the old "empty until first sync" behaviour back.
  Future<void> _seedRoomsFromLocalStore() async {
    try {
      final sw = Stopwatch()..start();
      final cached = seededAsJoined(await _backend.getRooms());
      _roomsSeeded = true;
      PerfTrace.event(
        'seed_read',
        n: cached.length,
        ms: sw.elapsedMilliseconds,
      );
      if (cached.isEmpty) return;
      // The read runs off the UI isolate, so a sync batch may have landed
      // before it returns. That batch lists only the rooms that changed; the
      // rest of the list is exactly what this read brings, so add the rooms
      // the store lacks instead of dropping the read.
      final added = store.addMissing(cached);
      PerfTrace.event('seed_added', n: added);
      if (added == 0) return;
      _logRestartSort('seed', store.rooms);
      // Empty nextBatch: this is not a sync response and carries no token.
      // Nothing persists BCSyncResult.nextBatch (it is read only by this
      // file's own poll loop), so this cannot corrupt a saved sync position.
      _add(_syncController, BCSyncResult('', rooms: store.rooms));
      await _hydrateMissingPreviews();
    } catch (e) {
      // Best-effort — see doc comment above. The trace keeps the reason.
      PerfTrace.event('seed_failed', error: e);
    }
  }

  final Map<String, Map<String, String>> _previewMemberNames = {};

  /// The core's room JSON carries only the sender id of the latest event, so
  /// the chat-list preview prefix would be the login localpart. Resolve the
  /// room-member display name (disambiguated like the chat header) and store
  /// it on the latest event. Group rooms only; best-effort.
  Future<void> _resolveLatestSenderNames() async {
    // Never overlap: a run already in flight is asked to go once more.
    if (_resolvingNames) {
      _resolveNamesAgain = true;
      return;
    }
    _resolvingNames = true;
    try {
      do {
        _resolveNamesAgain = false;
        await _resolveLatestSenderNamesOnce();
      } while (_resolveNamesAgain);
    } finally {
      _resolvingNames = false;
    }
  }

  bool _resolvingNames = false;
  bool _resolveNamesAgain = false;

  /// purpose: Upper bound on per-room member lookups running at once while
  /// resolving chat-list preview sender names; the list never waits for them.
  @visibleForTesting
  static const int kRoomWorkConcurrency = 8;

  /// Test hook: one pass of the preview sender-name resolution.
  @visibleForTesting
  Future<void> debugResolveLatestSenderNames() =>
      _resolveLatestSenderNamesOnce();

  Future<void> _resolveLatestSenderNamesOnce() async {
    var changed = false;
    final pending = <BCRoom>[];
    // REQ-CHAT-086: rooms that left the store lose their cached names.
    final liveRooms = store.rooms.toList();
    final liveIds = {for (final r in liveRooms) r.id};
    _previewMemberNames.removeWhere((id, _) => !liveIds.contains(id));
    for (final room in liveRooms) {
      final ev = room.latestEvent;
      final sid = ev?.senderId;
      if (ev == null ||
          sid == null ||
          room.isDirectChat ||
          room.membership != BCMembership.join ||
          (ev.senderName ?? '').isNotEmpty) {
        continue;
      }
      pending.add(room);
    }
    // Bounded parallelism: kRoomWorkConcurrency workers drain one queue.
    var next = 0;
    Future<void> worker() async {
      while (next < pending.length) {
        final room = pending[next++];
        final sid = room.latestEvent?.senderId;
        if (sid == null) continue;
        try {
          var names = _previewMemberNames[room.id];
          if (names == null || !names.containsKey(sid)) {
            // Display only: read the local store, never the network. A
            // partial map is safe: a sender missing from it is looked up
            // again on the next pass (the containsKey check above). The core
            // already disambiguated the names over the whole member list.
            names = {
              for (final m in await roomMembersLocal(_backend, room.id))
                if ((m.disambiguatedName ?? '').isNotEmpty)
                  m.userId: m.disambiguatedName!,
            };
            _previewMemberNames[room.id] = names;
          }
          final n = names[sid];
          if (n != null && store.setLatestSenderName(room.id, n)) {
            changed = true;
          }
        } catch (_) {}
      }
    }

    await Future.wait([
      for (var i = 0; i < kRoomWorkConcurrency; i++) worker(),
    ]);
    if (changed) _add(_syncController, BCSyncResult('', rooms: store.rooms));
  }

  /// A room this account has just created joins the store at once; the sync
  /// batch that carries it later merges into the same entry by id.
  void noteCreatedRoom(BCRoom room) {
    if (store.addMissing([room]) == 0) return;
    _add(_syncController, BCSyncResult('', rooms: store.rooms));
  }

  /// After a restart the SDK's in-memory latest-event cache is empty, so an
  /// encrypted room arrives from the local store with no latest event and the
  /// list would claim "no messages" although the (decryptable) history is
  /// there. Read the newest event of each such room from the local timeline
  /// and put it into the store as the preview. Best-effort per room.
  Future<void> _hydrateMissingPreviews() async {
    if (_hydratingPreviews) return;
    _hydratingPreviews = true;
    try {
      await _hydrateMissingPreviewsOnce();
    } finally {
      _hydratingPreviews = false;
    }
    _scheduleStalledPreviewRetry();
  }

  Timer? _previewRetryTimer;

  /// Whether some joined room still lacks a preview after a fetch that found
  /// nothing and has retries left (see [_previewRetryAttempts]).
  bool _previewRetryOutstanding() => store.rooms.any((room) {
    if (!RoomStore.lacksPreview(room) || room.membership != BCMembership.join) {
      return false;
    }
    final seen = _previewFetched[room.id];
    return seen != null &&
        seen.event == null &&
        seen.attempts < _previewRetryAttempts;
  });

  /// A fetch that came back empty or failed is retried by its own timer, not
  /// only when some other room's sync batch happens to start a pass: on a
  /// fresh sign-in of a quiet account no batch follows, and the room stayed
  /// on "no messages yet" for good although its history was a fetch away.
  void _scheduleStalledPreviewRetry() {
    if (!_started || _previewRetryTimer != null) return;
    if (!_previewRetryOutstanding()) return;
    _previewRetryTimer = Timer(Duration(milliseconds: previewRetryMillis), () {
      _previewRetryTimer = null;
      if (_started) unawaited(_hydrateMissingPreviews());
    });
  }

  bool _hydratingPreviews = false;

  /// Per room: the latest-event time the preview fetch last saw and what it
  /// found (null when nothing previewable or the fetch failed). A room is
  /// fetched again only when a newer event arrives; the stored result is
  /// re-applied locally if a later merge dropped the preview. A fetch that
  /// saw no visible events is retried a bounded number of times before its
  /// empty result counts as final: right after a restart the room keys have
  /// not landed yet, so the first fetches legitimately see nothing.
  final Map<String, ({int time, BCEvent? event, int fetchedAt, int attempts})>
  _previewFetched = {};

  /// An empty preview fetch is retried at most this many times, this far
  /// apart, before it counts as final (see [_previewFetched]).
  static const int _previewRetryAttempts = 6;
  static const int _previewRetryMillis = 5000;

  /// Test hook: the retry window for an empty preview fetch.
  @visibleForTesting
  int previewRetryMillis = _previewRetryMillis;

  /// purpose: Visible preview candidates for [roomId] from the local event
  /// cache only (REQ-CHAT-079).
  /// input: roomId: String.
  /// output: visible events, newest first; empty when the cache is unknown
  /// (null), empty, holds only invisible events, or the read threw.
  /// sideEffects: reads the local event cache; no network call.
  Future<Iterable<BCEvent>> _cachedVisibleEvents(String roomId) async {
    try {
      final cached = await roomMessagesCached(_backend, roomId, limit: 30);
      if (cached == null) return const [];
      return cached.events.where((e) => !e.isUnpreviewable).toList();
    } catch (_) {
      return const [];
    }
  }

  /// A fetch that saw no visible events (room keys not landed yet) is retried
  /// for a bounded window instead of being cached as final.
  bool _previewRetryable(
    ({int time, BCEvent? event, int fetchedAt, int attempts})? seen,
  ) =>
      seen != null &&
      seen.event == null &&
      seen.attempts < _previewRetryAttempts &&
      DateTime.now().millisecondsSinceEpoch - seen.fetchedAt >=
          previewRetryMillis;

  /// Whether a hydration pass has anything to do for [room]: a joined room
  /// without a preview that was never tried, has a newer latest event than
  /// the one tried, or is due for its bounded retry. An invite never is (the
  /// pass skips it), and a room already tried inside its retry window is not.
  bool _previewPassWanted(BCRoom room) {
    if (!RoomStore.lacksPreview(room) || room.membership != BCMembership.join) {
      return false;
    }
    final seen = _previewFetched[room.id];
    if (seen == null || seen.event != null)
      return true; // restore a dropped one
    return room.latestEventTime > seen.time || _previewRetryable(seen);
  }

  /// Hands a preview Dart chose to the core's chat list, when the backend is
  /// the live core: the core orders by the latest event and never chooses a
  /// preview itself. Best-effort: an unavailable core keeps the Dart preview.
  Future<void> _feedCoreLatestEvent(String roomId, BCEvent ev) async {
    final b = _backend;
    if (b is! ChatListLatestEventSink) return;
    try {
      await (b as ChatListLatestEventSink).chatListLatestEvent(
        roomId,
        jsonEncode(chatListEventJson(ev)),
      );
    } catch (_) {}
  }

  // START_PREVIEW_EMIT
  /// How long filled previews are gathered before one sync event reports them.
  static const Duration previewEmitWindow = Duration(milliseconds: 250);
  Timer? _previewEmitTimer;
  bool _previewEmitPending = false;

  /// purpose: Report filled previews once per [previewEmitWindow] instead of
  /// once per room: every event rebuilds each screen listening to the sync.
  /// input: none.
  /// output: none.
  /// sideEffects: arms the flush timer.
  void _previewsChanged() {
    _previewEmitPending = true;
    _previewEmitTimer ??= Timer(previewEmitWindow, _flushPreviewEmit);
  }

  /// purpose: Emit the pending preview report now; the end of a hydration pass
  /// calls it, so the last previews do not wait for the window.
  /// input: none.
  /// output: none.
  /// sideEffects: cancels the timer, emits on the sync stream.
  void _flushPreviewEmit() {
    _previewEmitTimer?.cancel();
    _previewEmitTimer = null;
    if (!_previewEmitPending || _syncController.isClosed) return;
    _previewEmitPending = false;
    _add(_syncController, BCSyncResult('', rooms: store.rooms));
  }
  // END_PREVIEW_EMIT

  /// purpose: Give every joined room that lacks a preview one from its
  /// newest visible event: local cache first, network page only as fallback
  /// (REQ-CHAT-079); bounded by [kRoomWorkConcurrency], retries as in
  /// [_previewFetched].
  /// input: none (reads [store]).
  /// output: `Future<void>` - completes when every pending room was tried.
  /// sideEffects: reads the event cache, network getMessages fallback,
  /// updates [store] previews and emits on the sync stream.
  Future<void> _hydrateMissingPreviewsOnce() async {
    final pending = <BCRoom>[];
    final liveRooms = store.rooms.toList();
    // REQ-CHAT-086: rooms that left the store lose their fetch record.
    final liveIds = {for (final r in liveRooms) r.id};
    _previewFetched.removeWhere((id, _) => !liveIds.contains(id));
    for (final room in liveRooms) {
      if (!RoomStore.lacksPreview(room) ||
          room.membership != BCMembership.join) {
        continue;
      }
      final seen = _previewFetched[room.id];
      final retryable = _previewRetryable(seen);
      if (seen != null && room.latestEventTime <= seen.time && !retryable) {
        // Already fetched for this latest event: no second fetch, only put
        // the earlier result back if a merge dropped it.
        final ev = seen.event;
        if (ev != null && store.hydratePreview(room.id, ev)) {
          await _feedCoreLatestEvent(room.id, ev);
          _previewsChanged();
        }
        continue;
      }
      // Recorded before the fetch so parallel passes do not pile up on one
      // room; a failed or empty fetch keeps the room retryable.
      _previewFetched[room.id] = (
        time: room.latestEventTime,
        event: null,
        fetchedAt: DateTime.now().millisecondsSinceEpoch,
        attempts: retryable ? seen!.attempts + 1 : 1,
      );
      pending.add(room);
    }
    // Bounded parallelism: kRoomWorkConcurrency workers drain one queue, so a
    // long room list is not fetched one room after another.
    var next = 0;
    Future<void> worker() async {
      while (next < pending.length) {
        final room = pending[next++];
        try {
          // REQ-CHAT-079: the local event cache first; the network page is
          // only the fallback for an unknown, empty or all-invisible cache.
          // Newest first, the convention of ChatController.lastEventId. A
          // reaction or its redaction is not a message to preview.
          // A cache whose newest message is older than the room's known
          // latest event time is behind (the newest never reached it before
          // a restart): it does not settle the preview, the network page does.
          var visible = await _cachedVisibleEvents(room.id);
          if (RoomStore.previewBehind(room, visible)) {
            try {
              final res = await _backend.getMessages(room.id, limit: 20);
              final fresh = res.events.where((e) => !e.isUnpreviewable);
              if (fresh.isNotEmpty) visible = fresh;
            } catch (_) {
              // Offline: an older cached preview beats none.
              if (visible.isEmpty) rethrow;
            }
          }
          if (visible.isEmpty) continue;
          _previewFetched[room.id] = (
            time: room.latestEventTime,
            event: visible.first,
            fetchedAt: DateTime.now().millisecondsSinceEpoch,
            attempts: 1,
          );
          if (store.hydratePreview(room.id, visible.first)) {
            await _feedCoreLatestEvent(room.id, visible.first);
            _previewsChanged();
          }
        } catch (_) {}
      }
    }

    if (pending.isEmpty) {
      _flushPreviewEmit();
      return;
    }
    await Future.wait([
      for (var i = 0; i < kRoomWorkConcurrency; i++) worker(),
    ]);
    _flushPreviewEmit();
    _logRestartSort('hydrated', store.rooms);
  }

  /// A poll or a room read still running when the session is disposed (an
  /// account switch) ends into a closed stream: there is nobody to tell.
  void _add<T>(StreamController<T> to, T value) {
    if (!to.isClosed) to.add(value);
  }

  /// purpose: One sync tick: poll the core, merge the batch into [store],
  /// emit, then run notification and redaction work after the emit
  /// (REQ-CHAT-079); reschedule the next tick.
  /// input: none.
  /// output: `Future<void>` - completes when the tick is done.
  /// sideEffects: network poll, auto-accept joins, store merge, sync stream
  /// emit, notifications, persisted known-latest map, schedules a timer.
  Future<void> _poll() async {
    if (!_started) return;
    final gen = _loopGen;
    try {
      final result = await _backend.syncPoll();
      await _readCoreSynced();
      final recovering = _consecutiveErrors > 0;
      _consecutiveErrors = 0;
      // result is null when the Rust side has no new batch ready yet (a
      // non-blocking "nothing since your last poll" marker, not an error) —
      // still reschedule so the loop keeps running instead of dying here.
      if (result != null) {
        final initialSync = _initialSyncPending;
        _initialSyncPending = false;
        final backlogOpen = _loginBacklogOpen;
        if (initialSync) {
          _loginBacklogOpen = result.rooms.isNotEmpty;
        } else if (result.rooms.isEmpty) {
          _loginBacklogOpen = false;
        }
        final notifyCandidates = <(BCRoom, BCEvent)>[];
        // REQ-CHAT-079: redaction notification work (it posts a platform
        // notification) is collected here and runs after the emit.
        final redactions = <(BCRoom, String)>[];
        var knownChanged = false;
        if (result.rooms.isNotEmpty) {
          for (final room in result.rooms) {
            _emitCallSignals(room);
            _autoSaveMedia(room);
            for (final rev in room.newEvents) {
              final rid = rev.isRedaction ? rev.redactsId : null;
              if (rid != null) redactions.add((room, rid));
            }
            final latestId = room.latestEvent?.id;
            if (latestId != null && latestId != _knownLatestEvents[room.id]) {
              final app = AppState();
              final ev = room.latestEvent;
              final previouslyUnread =
                  store.byId(room.id)?.hasNewMessages ?? false;
              // REQ-PUSH-012: only the room actually on screen right now is
              // suppressed while the app is foregrounded — `_isAppActive`
              // alone (with no room check) used to suppress every room's
              // notification just because *some* screen was open, so a
              // message arriving in room B while room A was open produced
              // no notification either. `app.activeRoomId` is set/cleared
              // by BCChatView as rooms open/close (see its own doc comment).
              final backlogRoom =
                  backlogOpen &&
                  !_knownLatestEvents.containsKey(room.id) &&
                  store.byId(room.id) == null;
              // REQ-PUSH-031: only the synchronous checks run here; the push
              // rule lookup and the avatar fetch run after the emit below.
              final suppressed =
                  initialSync ||
                  backlogRoom ||
                  (_isAppActive && app.activeRoomId == room.id) ||
                  ev?.senderId == _backend.userId ||
                  isEventTypeMuted(ev) ||
                  isRoomKindMuted(room) ||
                  (app.boolOf(SettingKeys.notifyFirstUnreadOnly) &&
                      previouslyUnread);
              if (!suppressed && ev != null) notifyCandidates.add((room, ev));
              _knownLatestEvents[room.id] = latestId;
              knownChanged = true;
            }
          }
          // REQ-ROOM-032 (#2892): auto-join invites *before* merging, so a
          // room that gets silently accepted this tick still merges in with
          // whatever membership the join call actually achieved (an invite
          // that fails to auto-join just merges in as a normal, still-
          // pending invite — no different from the setting being off).
          // REQ-CHAT-079: the joins of one batch run concurrently.
          await _autoAcceptInvites(result.rooms);
          // Merge incremental updates into the full list.
          store.merge(result.rooms);
          // A slow first sync may have landed rooms in matrix-sdk's local
          // store only after the initial (empty) seed read already ran, so
          // re-read it now to pick up anything the sync announced but did not
          // publish (e.g. a room that had not materialised yet).
          if (initialSync) {
            unawaited(_seedRoomsFromLocalStore());
          }
          if (!_firstMergeLogged) {
            _firstMergeLogged = true;
            _logRestartSort('merge1', store.rooms);
          }
          if (_updatesBadge) _updateBadge();
        }
        // Emit on every successful poll (not just when rooms changed) so
        // "Sending disabled · offline" clears even on empty long-poll responses.
        // A round that repeated what the store already holds (rooms present,
        // none of them changed) is not emitted: the list and the open chat
        // would rebuild for nothing, every second against a server that
        // echoes. It still emits as a heartbeat, so the "Synced" stamp stays
        // fresh, and after a failed poll, so the offline state clears.
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final quiet =
            !initialSync &&
            result.rooms.isNotEmpty &&
            !store.lastMergeChanged &&
            !recovering &&
            nowMs - _lastEmitMs < quietEmitHeartbeat.inMilliseconds;
        if (!quiet) {
          _lastEmitMs = nowMs;
          _add(
            _syncController,
            BCSyncResult(result.nextBatch, rooms: store.rooms),
          );
        }
        // The delta was delivered by the emission above; later emissions must
        // not carry it again.
        store.consumeDeltas();
        // REQ-CHAT-079: handleRedaction only edits the pending-notification
        // list and re-posts the notification; the merge does not read its
        // result, so it runs after the emit, chained in arrival order and
        // ahead of this batch's notifications, as before.
        if (redactions.isNotEmpty) {
          _notifyChain = _notifyChain.then((_) async {
            for (final (room, rid) in redactions) {
              try {
                await handleRedaction(room, rid);
              } catch (_) {}
            }
          });
        }
        // REQ-PUSH-031: notification work starts only after the screen has
        // its data, serialized so batches notify in arrival order.
        if (knownChanged) {
          _notifyChain = _notifyChain.then(
            (_) => _runNotifications(notifyCandidates, gen),
          );
          // REQ-PUSH-016: a local write, awaited after the emit so the
          // record is on disk before this poll completes.
          await _persistKnownLatestEvents();
        }
        if (result.rooms.isNotEmpty && !quiet) {
          unawaited(_resolveLatestSenderNames());
        }
        // Never during the login backlog; the batch that closes it (or any
        // later one) starts the single unawaited pass.
        if (!_loginBacklogOpen &&
            (result.rooms.isNotEmpty || backlogOpen) &&
            store.rooms.any(_previewPassWanted)) {
          unawaited(_hydrateMissingPreviews());
        }
      }
      if (await _checkSessionEnded()) return;
      if (gen != _loopGen) return;
      // Event-driven: the Rust wake (SyncWakeSource) re-kicks this loop when
      // the next payload/error is ready. Do not re-kick on every result here:
      // a backend that answers non-null on each poll (an empty batch counts)
      // would spin the drain loop on microtasks and never yield.
    } catch (e) {
      _consecutiveErrors++;
      _add(_errorController, e.toString());
      // A revoked token (401) on the sync call ends the session: name the
      // call that lost it, count-only, no token or id. The core owns the
      // token classification (CoreError.isAuthLost); this layer never matches
      // the Matrix errcode.
      if (e is CoreError && e.isAuthLost) {
        PerfTrace.authEvent('auth_lost', param: 'sync');
      }
      if (await _checkSessionEnded()) return;
      // The native loop sleeps its own 5 s -> 60 s backoff after a failed
      // sync and nothing tells it the network came back (no connectivity
      // listener). Restarting it while errors persist resets that sleep to
      // 5 s, so after a network return the next attempt is at most one Dart
      // backoff step (20 s) away instead of up to a minute.
      if (_consecutiveErrors >= 2) {
        unawaited(_backend.syncStart().then((_) {}, onError: (_) {}));
      }
      if (gen != _loopGen) return;
      // No Dart backoff timer here: a wake-capable backend's retry schedule
      // is the core's (it backs off itself and wakes Dart), and one without a
      // wake is drained by the 2 s safety net in [_drainPoll].
    }
  }

  /// purpose: When "Automatically accept room invitations" (REQ-ROOM-032,
  /// #2892) is on, silently join every room in this poll's [batch] that has
  /// [BCMembership.invite] — the same [MatrixBackend.joinRoom] call
  /// chat_list.dart's `_acceptInvite` makes — instead of leaving it for the
  /// user to Accept/Decline. Runs from [_poll] itself, not the UI, so it
  /// fires the moment sync sees a new (or, on the very first post-launch
  /// poll, pre-existing) invite even if the chat-list screen is never
  /// opened. Best-effort per room: a failed join just leaves that room a
  /// normal, still-pending invite (identical to the setting being off)
  /// rather than throwing out of the sync loop. The joins of one batch run
  /// concurrently, at most [kRoomWorkConcurrency] at a time (REQ-CHAT-079).
  /// input: batch: `List<BCRoom>` - this poll's rooms.
  /// output: `Future<void>` - completes when every join attempt has finished.
  /// sideEffects: network joinRoom calls, updates [_autoJoiningRoomIds].
  Future<void> _autoAcceptInvites(List<BCRoom> batch) async {
    if (!AppState().boolOf(SettingKeys.autoAcceptInvites)) return;
    final toJoin = <String>[];
    for (final room in batch) {
      if (room.membership != BCMembership.invite) {
        // No longer (or never was) pending — safe to retry a future invite
        // for this same room id from a clean slate.
        _autoJoiningRoomIds.remove(room.id);
        continue;
      }
      if (!_autoJoiningRoomIds.add(room.id)) continue; // already joining
      toJoin.add(room.id);
    }
    // REQ-CHAT-079: bounded parallel joins instead of one after another.
    var next = 0;
    Future<void> worker() async {
      while (next < toJoin.length) {
        final id = toJoin[next++];
        try {
          await _backend.joinRoom(id);
        } catch (_) {
          // Best-effort — leave it pending; the next poll (or a manual Accept
          // in the UI) can retry.
          _autoJoiningRoomIds.remove(id);
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < kRoomWorkConcurrency && i < toJoin.length; i++)
        worker(),
    ]);
  }

  /// purpose: A join succeeded in the core: show the room as joined now
  /// instead of waiting for a sync tick to move it out of the invite bucket.
  void markJoined(String roomId) {
    if (store.markJoined(roomId)) {
      _add(_syncController, BCSyncResult('', rooms: store.rooms));
    }
  }

  /// purpose: Encryption was enabled in the core: show the room encrypted now.
  void markEncrypted(String roomId) {
    if (store.markEncrypted(roomId)) {
      _add(_syncController, BCSyncResult('', rooms: store.rooms));
    }
  }

  /// purpose: Stop sync loop.
  void stop() {
    _knownWriteGap?.cancel();
    _knownWriteGap = null;
    if (_knownUnwritten) {
      _knownUnwritten = false;
      unawaited(_writeKnownLatestEvents());
    }
    _stopObservingLifecycle();
    _previewRetryTimer?.cancel();
    _previewRetryTimer = null;
    _previewEmitTimer?.cancel();
    _previewEmitTimer = null;
    _started = false;
    _loopGen++;
    _pollQueued = false;
    _safetyTimer?.cancel();
    _safetyTimer = null;
    if (_backend is SyncWakeSource) {
      try {
        (_backend as SyncWakeSource).setSyncWakeListener(null);
      } catch (_) {}
    }
  }

  /// purpose: Suppress local notifications while the app is in the foreground.
  /// Reading WidgetsBinding requires the binding to exist; in headless tests
  /// it isn't initialized, so fall back to showing notifications.
  bool get _isAppActive {
    try {
      return WidgetsBinding.instance.lifecycleState ==
          AppLifecycleState.resumed;
    } catch (_) {
      return false;
    }
  }

  /// purpose: Build notification text for a latest event with no body (e.g. a
  /// reaction) — "👍" or "Reacted with 👍" (#2220), in [l10n]'s language.
  String? reactionNotificationText(BCEvent? ev, L10n l10n) =>
      _reactionText(ev, l10n);

  /// purpose: Full notification body — applies "Show message content"
  /// (#49/#1588) on top of [_reactionText] / message body. When content is
  /// shown, prefixes the sender's short name (FC #3101).
  String notificationBody(BCEvent? ev, L10n l10n) {
    if (!AppState().boolOf(SettingKeys.showContent)) {
      return l10n.chatViewNewMessageTooltip;
    }
    final body = ev?.body?.isNotEmpty == true
        ? ev!.body!
        : _reactionText(ev, l10n);
    if (body == null || body.isEmpty) return '';
    final sender = ev?.senderId;
    if (sender == null || ev?.eventType == 'm.reaction') return body;
    // Short localpart: @alice:example.org -> alice
    final local = sender.split(':').first;
    final name = local.startsWith('@') ? local.substring(1) : local;
    return '$name: $body';
  }

  String? _reactionText(BCEvent? ev, L10n l10n) {
    if (ev == null) return null;
    final relatesTo = ev.content?['m.relates_to'];
    if (relatesTo is Map && ev.eventType == 'm.reaction') {
      final key = relatesTo['key']?.toString() ?? 'reacted';
      return l10n.notificationReactedWith(key);
    }
    return null;
  }

  /// purpose: True when this event's type has been toggled off in
  /// Notification settings (#2220 reactions, #2251 avatar changes, #3130
  /// edits, #566/#2914 redactions) — independent of per-room mute/mentions.
  bool isEventTypeMuted(BCEvent? ev) {
    if (ev == null) return false;
    final app = AppState();
    if (ev.eventType == 'm.reaction')
      return !app.boolOf(SettingKeys.notifyReactions);
    if (ev.eventType == 'm.room.avatar')
      return !app.boolOf(SettingKeys.notifyAvatarChanges);
    if (ev.isRedaction) return !app.boolOf(SettingKeys.notifyRedactions);
    if (ev.isEdited) return !app.boolOf(SettingKeys.notifyEdits);
    return false;
  }

  /// REQ-MEDIA-067: hands this poll's incoming photos/videos to the per-room
  /// auto-save. Only touches storage when the delta really holds media, and
  /// never lets a failure reach the sync loop.
  late final MediaAutoSave mediaAutoSave = MediaAutoSave(
    prefs: SharedPreferences.getInstance,
    fetcher: buildAutoSaveFetcher(
      download: _backend.downloadMedia,
      decrypt: _backend.decryptMedia,
    ),
    sink: PlatformAutoSaveSink(),
    ownUserId: () => _backend.userId,
  );

  void _autoSaveMedia(BCRoom room) {
    if (!room.newEvents.any((e) => MediaAutoSave.kindOf(e) != null)) return;
    unawaited(
      mediaAutoSave.handle(room.id, room.newEvents).catchError((Object e) {
        debugPrint('media auto-save failed: $e');
        return 0;
      }),
    );
  }

  /// purpose: Scan [room]'s [BCRoom.newEvents] (this poll's timeline delta)
  /// for Matrix call-signaling events and publish each on [onCallSignal]
  /// (REQ-CALL-002/003). This is the ONLY place in the app that ever
  /// notices an `m.call.invite`/`m.call.candidates`/`m.call.answer`/
  /// `m.call.hangup` — there is no separate call-specific sync path, it
  /// rides the same per-room timeline delta everything else does.
  void _emitCallSignals(BCRoom room) {
    for (final ev in room.newEvents) {
      final type = ev.eventType;
      if (type == null || !type.startsWith('m.call.')) continue;
      final content = ev.content;
      final callId = content?['call_id']?.toString();
      if (callId == null || callId.isEmpty) continue;
      _add(
        _callSignalController,
        BCCallSignal(
          roomId: room.id,
          callId: callId,
          type: type.substring('m.call.'.length),
          senderId: ev.senderId ?? '',
          originServerTs: ev.originServerTs,
          content: content ?? const {},
        ),
      );
    }
  }

  /// purpose: True when this room's kind (direct message vs. group room) has
  /// been toggled off entirely (#2764, #2878) — independent of per-room
  /// mute/mentions-only.
  bool isRoomKindMuted(BCRoom room) {
    final app = AppState();
    return room.isDirectChat
        ? !app.boolOf(SettingKeys.notifyDirectMessages)
        : !app.boolOf(SettingKeys.notifyGroupRooms);
  }

  /// purpose: Download+cache a room's avatar image through the core's
  /// authenticated media download, for use as a notification icon/attachment
  /// (#664). Best-effort: any failure (no network, no avatar, no session)
  /// just means no icon, never an exception.
  Future<Uint8List?> _avatarBytes(BCRoom room) async {
    final mxc = room.avatarUrl;
    if (mxc == null || mxc.isEmpty) return null;
    final cached = _avatarCache[mxc];
    if (cached != null) return cached;
    try {
      final dir = await AppDirs.temporary();
      final dest = '${dir.path}/bc_avatar_${room.id.hashCode}.media';
      final res = await _backend
          .downloadMedia({'mxc': mxc, 'dest': dest})
          .timeout(const Duration(seconds: 5));
      if (res['error'] != null) return null;
      final bytes = await File(dest).readAsBytes();
      if (bytes.isEmpty) return null;
      if (_avatarCache.length >= 30)
        _avatarCache.remove(_avatarCache.keys.first);
      _avatarCache[mxc] = bytes;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// purpose: Write the room avatar to a stable temp file for Darwin's
  /// notification attachment API, which needs a file path, not raw bytes
  /// (#664, iOS/macOS only).
  Future<String?> _avatarAttachmentPath(BCRoom room) async {
    if (!(Platform.isIOS || Platform.isMacOS)) return null;
    final bytes = await _avatarBytes(room);
    if (bytes == null) return null;
    try {
      final dir = await AppDirs.temporary();
      final file = File('${dir.path}/bc_avatar_${room.id.hashCode}.jpg');
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// purpose: Resolve the effective sound *name* for a room: its own
  /// override if set, else the app-wide default (#1556/#1636, #1930) — one
  /// of 'default' (platform system sound), 'chime' (BareChat's own bundled
  /// tone, REQ-PUSH-003/017), or 'silent'.
  @visibleForTesting
  String effectiveSoundNameFor(String roomId) {
    final app = AppState();
    final perRoom = app.roomSound(roomId);
    return perRoom.isNotEmpty ? perRoom : app.notificationSound;
  }

  /// purpose: Whether [soundName] should play any sound at all (REQ-PUSH-003).
  bool _soundEnabled(String soundName) => soundName != 'silent';

  /// purpose: Android `(channelId, channelName, sound)` for [soundName]
  /// (REQ-PUSH-003/017). A `NotificationChannel`'s sound is fixed the
  /// *first* time Android creates it — channel settings (including sound)
  /// are immutable afterward on Android 8+, so `AndroidNotificationDetails`'
  /// `playSound`/`sound` fields on a later `.show()` call are silently
  /// ignored once a channel with that id already exists (confirmed against
  /// the plugin's own Android source: `createNotificationChannel` is a
  /// no-op when the channel id is already registered). That means a single
  /// shared 'messages' channel could never actually offer more than
  /// whichever sound it happened to be created with the very first time —
  /// each distinct choice needs its own channel id so a user who already
  /// has a 'messages' channel from before this fix still gets the new
  /// 'chime'/'silent' options working the first time they're selected.
  /// `notification_chime.ogg` (android/app/src/main/res/raw/) is the same
  /// audio as `assets/sounds/notification.ogg`/`ios/Runner/notification.caf`
  /// — real, bundled, audibly distinct from the platform default, not a
  /// placeholder.
  @visibleForTesting
  ({String channelId, String channelName, AndroidNotificationSound? sound})
  androidChannelFor(String soundName, L10n l10n) {
    switch (soundName) {
      case 'chime':
        return (
          channelId: 'messages_chime',
          channelName: l10n.notificationChannelMessagesChime,
          sound: const RawResourceAndroidNotificationSound(
            'notification_chime',
          ),
        );
      case 'silent':
        return (
          channelId: 'messages_silent',
          channelName: l10n.notificationChannelMessagesSilent,
          sound: null,
        );
      default:
        return (channelId: 'messages', channelName: l10n.messages, sound: null);
    }
  }

  /// purpose: iOS/macOS custom sound filename for [soundName], or null to
  /// let the OS play its platform-default sound (REQ-PUSH-003/017).
  /// 'notification.caf' is already bundled into the iOS Runner target's
  /// Resources build phase (ios/Runner.xcodeproj/project.pbxproj) — the
  /// exact Darwin-format conversion of the same source audio as
  /// 'notification_chime.ogg' above, so "chime" is the same real sound on
  /// every platform, not merely present on Android.
  @visibleForTesting
  String? darwinSoundFor(String soundName) =>
      soundName == 'chime' ? 'notification.caf' : null;

  /// purpose: Short sender display name for a room notification's `Person`
  /// object (REQ-PLAT-031) — prefers the resolved [BCEvent.senderName],
  /// falling back to the same "@alice:example.org -> alice" localpart
  /// shortening [notificationBody] applies as its text prefix, so a
  /// missing display name still degrades gracefully.
  String _shortSenderName(BCEvent? ev, L10n l10n) {
    final displayName = ev?.senderName;
    if (displayName != null && displayName.isNotEmpty) return displayName;
    final sender = ev?.senderId;
    if (sender == null) return l10n.notificationSomeone;
    final local = sender.split(':').first;
    return local.startsWith('@') ? local.substring(1) : local;
  }

  /// purpose: The message text alone, honoring "Show message content"
  /// (#49/#1588) — same content [notificationBody] shows, minus the sender
  /// prefix, since REQ-PLAT-031's `Person`-per-[Message] already carries
  /// the sender separately.
  String _bareMessageText(BCEvent? ev, L10n l10n) {
    if (!AppState().boolOf(SettingKeys.showContent)) {
      return l10n.chatViewNewMessageTooltip;
    }
    final body = ev?.body?.isNotEmpty == true
        ? ev!.body!
        : _reactionText(ev, l10n);
    return (body == null || body.isEmpty)
        ? l10n.chatViewNewMessageTooltip
        : body;
  }

  /// REQ-PLAT-034: the Reply/Mark-as-read actions shown on a room
  /// notification. Android Auto's car notification UI (and Wear OS)
  /// specifically look for an action tagged with `SEMANTIC_ACTION_REPLY` to
  /// decide which action is *the* hands-free reply affordance — a plain
  /// action with a `RemoteInput` attached but no semantic tag is not
  /// guaranteed to be recognized as one by either surface, even though it
  /// already renders fine as an ordinary phone-notification button (which is
  /// why this went unnoticed: the reply button visibly worked on the
  /// phone itself the whole time). Likewise `mark_read` is tagged
  /// `SEMANTIC_ACTION_MARK_AS_READ`. Extracted as its own list (rather than
  /// inlined in the `AndroidNotificationDetails` below) so the exact
  /// actions/semantic tags are unit-testable without a real
  /// notification-plugin platform channel, same rationale as
  /// [messagingStyleFor] below.
  @visibleForTesting
  static List<AndroidNotificationAction> messageNotificationActions(
    L10n l10n,
  ) => [
    AndroidNotificationAction(
      'reply',
      l10n.reply,
      inputs: [
        AndroidNotificationActionInput(
          label: l10n.notificationActionReplyInputLabel,
        ),
      ],
      semanticAction: SemanticAction.reply,
    ),
    AndroidNotificationAction(
      'mark_read',
      l10n.markAsRead,
      semanticAction: SemanticAction.markAsRead,
    ),
  ];

  /// Builds the Android MessagingStyle notification content for [roomId]'s
  /// currently pending (not-yet-shown) messages (REQ-PLAT-031) — this is
  /// what Android renders inside a Priority Conversation/bubble's content
  /// view, so its accuracy directly determines whether the bubble's
  /// preview text and sender line match the room's latest message. Kept
  /// separate from the notification-showing path below so it's
  /// unit-testable without a real notification-plugin platform channel.
  /// Returns null when nothing is pending for [roomId] (nothing to show).
  @visibleForTesting
  MessagingStyleInformation? messagingStyleFor(
    String roomId, {
    required String conversationTitle,
    required bool isGroup,
    required L10n l10n,
    AndroidIcon<Object>? icon,
    bool locked = false,
  }) {
    final pending = _pendingMessages[roomId];
    if (pending == null || pending.isEmpty) return null;
    return MessagingStyleInformation(
      Person(name: l10n.you),
      conversationTitle: isGroup ? conversationTitle : null,
      groupConversation: isGroup,
      messages: [
        for (final m in pending)
          Message(
            locked ? l10n.chatViewNewMessageTooltip : m.text,
            m.timestamp,
            locked
                ? Person(name: conversationTitle, icon: icon)
                : Person(name: m.senderName, icon: icon, key: m.senderId),
          ),
      ],
    );
  }

  /// purpose: Show (or update) the expandable, grouped, icon-carrying
  /// notification for a room's new event, then refresh the cross-room group
  /// summary (#61/#617/#242/#2763, #664, #228/#250/#294, #515).
  Future<void> _showRoomNotification(BCRoom room, BCEvent? ev) async {
    final l10n = await loadNotificationL10n();
    final pending =
        _pendingMessages.putIfAbsent(room.id, () => <_PendingMessage>[])..add((
          eventId: ev?.id,
          body: notificationBody(ev, l10n),
          senderId: ev?.senderId ?? room.id,
          senderName: _shortSenderName(ev, l10n),
          text: _bareMessageText(ev, l10n),
          timestamp: DateTime.now(),
        ));
    if (pending.length > _kMaxInboxLines) {
      pending.removeRange(0, pending.length - _kMaxInboxLines);
    }
    await _postRoomNotification(
      room,
      l10n: l10n,
      body: notificationBody(ev, l10n),
      payloadEventId: ev?.id,
      senderName: pending.last.senderName,
    );
  }

  /// purpose: (Re)post the single per-room notification (id is the room's
  /// hash, so grouping per room is unchanged) from the current pending lines.
  String? _lastPostedBody;

  @visibleForTesting
  String? get lastPostedBodyForTest => _lastPostedBody;

  Future<void> _postRoomNotification(
    BCRoom room, {
    required L10n l10n,
    required String body,
    required String? payloadEventId,
    required String senderName,
  }) async {
    final locked = await notificationsLocked();
    final shownBody = locked ? l10n.chatViewNewMessageTooltip : body;
    _lastPostedBody = shownBody;
    final avatarBytes = await _avatarBytes(room);
    final attachmentPath = await _avatarAttachmentPath(room);
    final effectiveSound = effectiveSoundNameFor(room.id);
    final soundEnabled = _soundEnabled(effectiveSound);
    final androidChannel = androidChannelFor(effectiveSound, l10n);
    final darwinSound = darwinSoundFor(effectiveSound);
    final title = room.displayName;
    String? account;
    try {
      account = _backend.userId;
    } catch (_) {}
    final payload = NotificationTarget(
      room.id,
      eventId: payloadEventId == null || payloadEventId.isEmpty
          ? null
          : payloadEventId,
      account: account,
    ).payload;
    // REQ-PLAT-031: publish/refresh this room's dynamic conversation
    // shortcut *before* the notification below that references it via
    // `shortcutId` — Android needs a matching, already-published shortcut
    // (Person + LocusId + CATEGORY_CONVERSATION, see MainActivity.kt's
    // `im.barechat/shortcuts` channel) for a notification to be considered
    // bubble-eligible at all; publishing it alongside/first avoids a race
    // against whichever check Android's NotificationManager runs on
    // `.show()`. No-ops on non-Android platforms and best-effort on
    // failure, same as the notification-show call below.
    await ConversationShortcuts.publish(
      roomId: room.id,
      shortLabel: title,
      personName: locked ? title : senderName,
      personIcon: avatarBytes,
    );
    try {
      await noteNotificationShown(room.id.hashCode);
      await _notifPlugin?.show(
        id: room.id.hashCode,
        title: title,
        body: shownBody,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            androidChannel.channelId,
            androidChannel.channelName,
            importance: Importance.high,
            priority: Priority.high,
            groupKey: _groupKey,
            largeIcon: avatarBytes == null
                ? null
                : ByteArrayAndroidBitmap(avatarBytes),
            playSound: soundEnabled,
            sound: androidChannel.sound,
            // REQ-PLAT-031: shortcutId + a real MessagingStyle (Person per
            // message) is what Android's Priority Conversations/bubbles
            // read their preview text and sender avatar from — the
            // previous InboxStyle digest had no per-sender/avatar
            // structure at all, so a bubble built from it would fall back
            // to generic/blank content. shortcutId alone still doesn't
            // make Android *offer* bubbling for this conversation on its
            // own — that additionally needs a matching dynamic shortcut
            // actually published via ShortcutManagerCompat, which is what
            // the ConversationShortcuts.publish call above this try block
            // does (native half: MainActivity.kt's `im.barechat/shortcuts`
            // channel). Whether Android's notification UI actually offers
            // the bubble affordance for real still needs on-device
            // confirmation — see this requirement's audit entry.
            shortcutId: room.id,
            styleInformation: messagingStyleFor(
              room.id,
              conversationTitle: title,
              isGroup: !room.isDirectChat,
              l10n: l10n,
              icon: avatarBytes == null
                  ? null
                  : ByteArrayAndroidIcon(avatarBytes),
              locked: locked,
            ),
            // REQ-PLAT-034: `NotificationCompat.CATEGORY_MESSAGE` is the
            // documented category for messaging notifications — Android
            // Auto's car notification UI (and ranking generally) uses it to
            // recognize this as a message rather than a generic alert.
            category: AndroidNotificationCategory.message,
            actions: locked ? const [] : messageNotificationActions(l10n),
          ),
          iOS: DarwinNotificationDetails(
            categoryIdentifier: locked ? null : _kMessageNotificationCategoryId,
            presentSound: soundEnabled,
            sound: darwinSound,
            threadIdentifier: room.id,
            attachments: attachmentPath == null
                ? null
                : [DarwinNotificationAttachment(attachmentPath)],
          ),
          macOS: DarwinNotificationDetails(
            categoryIdentifier: locked ? null : _kMessageNotificationCategoryId,
            presentSound: soundEnabled,
            sound: darwinSound,
            threadIdentifier: room.id,
            attachments: attachmentPath == null
                ? null
                : [DarwinNotificationAttachment(attachmentPath)],
          ),
        ),
        payload: payload,
      );
    } catch (_) {
      // Never let a notification-plugin failure surface as a sync error —
      // the sync itself succeeded; showing the notification is best-effort.
    }
    await _refreshGroupSummary();
  }

  /// purpose: Rooms with at least one not-yet-shown message right now —
  /// the shared basis for both [shouldShowGroupSummary] and
  /// [groupSummaryLines] (REQ-PUSH-010).
  Iterable<MapEntry<String, List<_PendingMessage>>> get _roomsWithPending =>
      _pendingMessages.entries.where((e) => e.value.isNotEmpty);

  /// purpose: Whether the cross-room group-summary notification should be
  /// showing right now (REQ-PUSH-010, #61/#617/#242/#2763) — Android only
  /// groups multiple rooms' notifications together once at least 2 have
  /// pending messages; a single room's own notification is already
  /// expandable via its [MessagingStyleInformation]. `@visibleForTesting`
  /// so the threshold is unit-testable without a real notification-plugin
  /// platform channel (same rationale as [messagingStyleFor]).
  @visibleForTesting
  bool get shouldShowGroupSummary => _roomsWithPending.length >= 2;

  /// purpose: The exact inbox lines the group-summary notification shows
  /// right now — one `"<room name>: <latest message>"` line per room with
  /// pending messages (REQ-PUSH-010). Mirrors precisely what
  /// [_refreshGroupSummary] passes to [InboxStyleInformation]; extracted so
  /// the grouped content itself (not just that grouping happens) is
  /// unit-testable.
  @visibleForTesting
  List<String> get groupSummaryLines => [
    for (final e in _roomsWithPending)
      '${store.byId(e.key)?.displayName ?? e.key}: ${e.value.last.text}',
  ];

  /// purpose: The group-summary text ("N rooms with new messages") in the
  /// app's active locale: the in-app language override when set, otherwise the
  /// device locale, resolved the same way the UI resolves it. Loaded straight
  /// from [L10n] because notifications have no BuildContext.
  @visibleForTesting
  Future<String> groupSummaryText(int roomCount) async {
    return (await loadNotificationL10n()).notificationGroupSummary(roomCount);
  }

  /// purpose: Android group-summary notification so multiple rooms' unread
  /// messages collapse/expand together in the tray (#61/#617/#242/#2763).
  /// Cancelled once fewer than 2 rooms have pending lines — a single room's
  /// own notification is already expandable via [InboxStyleInformation].
  Future<void> _refreshGroupSummary() async {
    // Only Android groups notifications under a summary; elsewhere it is one
    // more notification for every message.
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      if (!shouldShowGroupSummary) {
        await cancelShownNotification(
          _groupSummaryId,
          () async => _notifPlugin?.cancel(id: _groupSummaryId),
        );
        return;
      }
      final roomCount = _roomsWithPending.length;
      final l10n = await loadNotificationL10n();
      final summaryLines = await notificationsLocked()
          ? [
              for (final e in _roomsWithPending)
                '${store.byId(e.key)?.displayName ?? e.key}: '
                    '${l10n.chatViewNewMessageTooltip}',
            ]
          : groupSummaryLines;
      final summary = l10n.notificationGroupSummary(roomCount);
      await noteNotificationShown(_groupSummaryId);
      await _notifPlugin?.show(
        id: _groupSummaryId,
        title: 'BareChat',
        body: summary,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'messages',
            l10n.messages,
            importance: Importance.high,
            priority: Priority.high,
            groupKey: _groupKey,
            setAsGroupSummary: true,
            styleInformation: InboxStyleInformation(
              summaryLines,
              contentTitle: summary,
            ),
          ),
        ),
      );
    } catch (_) {
      // Best-effort, same rationale as _showRoomNotification's catch.
    }
  }

  /// purpose: Update the launcher badge with the total unread count, unless
  /// badges are disabled (#2123, #2322).
  void _updateBadge() {
    final app = AppState();
    Future<void> update() async {
      try {
        if (!app.boolOf(SettingKeys.badgeCount)) {
          await FlutterAppBadger.removeBadge();
          return;
        }
        final unread = unreadCount;
        if (unread > 0) {
          // #2322: cap badge so it stays readable.
          await FlutterAppBadger.updateBadgeCount(unread > 99 ? 99 : unread);
        } else {
          await FlutterAppBadger.removeBadge();
        }
      } catch (_) {
        // Badge plugin has no implementation on some platforms (e.g. Linux) —
        // best-effort, never crash the sync loop.
      }
    }

    update();
  }

  /// purpose: A redaction removed [redactedEventId]: drop its line from the
  /// room's pending notification. If nothing is left the room notification
  /// (and the group summary) is cancelled; otherwise the notification is
  /// re-posted with the remaining lines. No-op when the event was never
  /// shown. Returns true when a pending line was removed.
  Future<bool> handleRedaction(BCRoom room, String redactedEventId) async {
    final pending = _pendingMessages[room.id];
    if (pending == null) return false;
    final before = pending.length;
    pending.removeWhere((m) => m.eventId == redactedEventId);
    if (pending.length == before) return false;
    if (pending.isEmpty) {
      cancelRoomNotification(room.id);
    } else {
      await _postRoomNotification(
        room,
        l10n: await loadNotificationL10n(),
        body: pending.last.body,
        payloadEventId: pending.last.eventId,
        senderName: pending.last.senderName,
      );
    }
    return true;
  }

  /// purpose: Cancel notification for a specific room.
  void cancelRoomNotification(String roomId) {
    unawaited(
      cancelShownNotification(
        roomId.hashCode,
        () async => _notifPlugin?.cancel(id: roomId.hashCode),
      ),
    );
    _pendingMessages.remove(roomId);
    unawaited(_refreshGroupSummary());
    _updateBadge();
  }

  /// Test-only seam onto the private notification path, so REQ-PLAT-031's
  /// MessagingStyle/Person content can be exercised (via [messagingStyleFor]
  /// afterward) without driving a full fake sync-poll round trip.
  @visibleForTesting
  Future<void> debugShowRoomNotification(BCRoom room, BCEvent? ev) =>
      _showRoomNotification(room, ev);

  /// Test-only read-only view of [_knownLatestEvents] (REQ-PUSH-016) — lets
  /// a test confirm the "already notified" cache survives a simulated
  /// restart (a fresh [SyncUseCase] instance loading what a previous one
  /// persisted) without depending on the separate mute/foreground
  /// suppression logic that also happens to touch this same map.
  @visibleForTesting
  Map<String, String> get knownLatestEventsForTest =>
      Map.unmodifiable(_knownLatestEvents);

  void dispose() {
    stop();
    _syncController.close();
    _errorController.close();
    _callSignalController.close();
  }
}

/// Calls [_onResumed] when the app returns to the foreground after a real
/// `paused`, and only then.
///
/// `paused` is the state in which Android freezes the process and its
/// sockets die. A plain window focus change on desktop (inactive -> resumed)
/// never froze anything, and restarting the native loop on it aborted the
/// running sync round and the E2EE requests with it. A desktop minimise
/// reports `hidden`, not `paused`, and the process keeps running too, so
/// `hidden` does not arm the restart either. The paused flag survives the
/// inactive/hidden steps Android passes through on the way back (paused ->
/// hidden -> inactive -> resumed) and is cleared by the restart.
class _ResumeObserver with WidgetsBindingObserver {
  _ResumeObserver(this._onResumed, this._onLeft);
  final void Function() _onResumed;
  final void Function() _onLeft;
  bool _wasPaused = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _onLeft();
    if (state == AppLifecycleState.paused) {
      _wasPaused = true;
    } else if (state == AppLifecycleState.resumed) {
      final wasPaused = _wasPaused;
      _wasPaused = false;
      if (wasPaused) _onResumed();
    }
  }
}
