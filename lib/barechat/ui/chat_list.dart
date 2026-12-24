// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/features/whats_new.dart';
import 'package:barechat/barechat/ui/store_choice.dart';
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/hub/hub_list_row.dart';
import 'package:barechat/barechat/ui/local_location.dart' show localHomeRoute;
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/ui/add_account.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:barechat/barechat/domain/bounded_parallel.dart';
import 'package:barechat/barechat/domain/chat_list_core_input.dart';
import 'package:barechat/barechat/domain/chat_list_state.dart';
import 'package:barechat/barechat/domain/hidden_messages.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_disambiguation.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/agent/reminders_runtime.dart';
import 'package:barechat/barechat/agent/ui/agent_list_entry.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/burst_coalescer.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';
// ScrollCacheExtent lives in rendering and is the non-deprecated spelling of
// the cache extent this row needs; see the comment in _filterChips.
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/domain/startup_progress.dart';
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:barechat/barechat/ui/room_directory.dart';
import 'package:barechat/barechat/ui/sign_out_progress.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:barechat/barechat/ui/widgets/startup_progress_label.dart';

class BCChatList extends StatefulWidget {
  /// DI seam for tests (same shape as BCSpacesSidebar's own `rooms`
  /// parameter — see spaces_sidebar.dart): when non-null, every internal
  /// room-list read in this widget uses [rooms] instead of the real
  /// backend-singleton-backed room list (`BareChatBackend().rooms`), and
  /// `initState`'s own "still empty? kick off a real sync" startup logic is
  /// skipped entirely, since a test-supplied list has no live session behind
  /// it to sync. [isLoggedIn], when non-null, substitutes for the real
  /// `BareChatBackend().isLoggedIn` check that otherwise early-returns to
  /// `/bc/login` — the real backend delegates that check all the way through
  /// to the Matrix Rust-SDK FFI layer (rust_sdk_backend.dart), which has no
  /// in-memory fake/demo-login seam, so a test has no other way past that
  /// gate to reach this widget's real post-login body (populated or empty
  /// room list). Both default to null, which reproduces exactly today's
  /// production behavior: the real backend singleton's live room list and
  /// login state, completely unchanged.
  final List<BCRoom>? rooms;
  final bool? isLoggedIn;

  /// Set by a shell that already hosts this list (AdaptiveChatShell on a room
  /// route): a tap then opens the room in that shell's pane. Null for a list
  /// that hosts the shell itself on `/bc/rooms` or stands alone.
  final ShellController? shell;

  const BCChatList({super.key, this.rooms, this.isLoggedIn, this.shell});

  @override
  BCChatListController createState() => BCChatListController();
}

/// purpose: The in-app SnackBar text for [room]'s newly-arrived message
/// (REQ-PUSH-002). Whether a banner shows at all (grown count, muted, burst
/// cooling) is the core's decision (chat_list_banner.rs); this only words it.
/// It is the only in-app substitute for a system notification while the app
/// is foregrounded (see SyncUseCase._isAppActive), so it must name the sender,
/// not just the room.
///
/// A free top-level function and `@visibleForTesting` so the wording is
/// unit-testable without mounting the full [BCChatList] widget, which needs a
/// live logged-in Matrix session with no fake seam (see
/// chat_list_layout_lifecycle_test.dart's own doc comment on the constraint).
@visibleForTesting
String inAppNotificationText(
  BCRoom room, {
  required String newMessageLabel,
}) {
  final ev = room.latestEvent;
  final sender = ev?.senderName?.isNotEmpty == true
      ? ev!.senderName!
      : ev?.senderId != null
      ? shortSenderId(ev!.senderId!)
      : null;
  final body = ev?.body?.isNotEmpty == true ? ev!.body! : newMessageLabel;
  final roomLabel = room.displayName;
  // A 1:1 DM's sender IS the room, for the user's purposes — naming the
  // room too would just repeat the same person. A group room needs both, so
  // a message from Alice in "Project X" doesn't read as if the room itself
  // were named Alice.
  if (sender == null) return '$roomLabel: $body';
  return room.isDirectChat ? '$sender: $body' : '$roomLabel · $sender: $body';
}

/// Who invited the viewer: local nickname, then the inviter's display name
/// carried on the invite event (`senderName`), then the localpart.
@visibleForTesting
String inviterLabel(BCRoom room, Map<String, String> nicknames) {
  final ev = room.latestEvent;
  final dn = ev?.senderName;
  return displayNameFor(ev?.senderId, nicknames, {
    if (ev?.senderId != null && dn != null) ev!.senderId!: dn,
  });
}

// REQ-ROOM-028: `direct`/`groups` split the room list by room.isDirectChat
// (excluding spaces from both, since a space is neither).
// REQ-ROOM-030/REQ-FIND-009: `archived` is the dedicated view for rooms
// carrying the app's own im.barechat.archived tag — see `_filteredRooms`
// for how every other filter hides them (the whole point of archiving).
enum BCChatFilter {
  all,
  unread,
  invites,
  spaces,
  direct,
  groups,
  mentions,
  muted,
  fav,
  archived,
}

// Base state holding the private members shared by the chat list controller
// and its behavior mixins. Lives in the same library so mixins can access the
// private fields while keeping the controller class small.
abstract class BCChatListState extends State<BCChatList>
    with ErrorHandler<BCChatList> {
  final ScrollController scrollController = ScrollController();

  final BareChatBackend _backend = BareChatBackend();

  bool _initialLoading = true;
  String? _syncError;
  DateTime? _lastSync;
  StreamSubscription<void>? _syncOkSub;
  StreamSubscription<void>? _syncErrSub;

  /// A sync THIS screen asked for is in flight. The header's spinner says
  /// "working on it", so it belongs to work whose start the user can see -- a
  /// pull-to-refresh, the Sync now menu item, an account switch -- and not to
  /// the background long-poll, which returns on its own schedule forever and
  /// would keep the indicator alive permanently (see the header).
  bool _syncing = false;
  final _searchCtrl = TextEditingController();
  /// Inactive-rooms section is expanded; persisted under
  /// [_inactiveExpandedPref] like the favourites section's collapsed flag.
  bool _inactiveExpanded = false;
  // The five choices below feed the core's chat list config; assigning one
  // marks the core state stale (see [_coreState]).
  String _searchQueryValue = '';
  String get _searchQuery => _searchQueryValue;
  set _searchQuery(String v) {
    _searchQueryValue = v;
    _coreStale = true;
  }

  BCChatFilter _filterValue = BCChatFilter.all;
  BCChatFilter get _filter => _filterValue;
  set _filter(BCChatFilter v) {
    _filterValue = v;
    _coreStale = true;
  }

  // REQ-FIND-017: invite count seen by the previous evaluation of
  // _dropInvitesFilterWhenNoInvites (null before the first one), and whether
  // the one-time cold-start check of the restored filter has run yet.
  int? _lastInviteCount;
  bool _invitesRestoreChecked = false;
  bool _hideEmptyValue = false;
  bool get _hideEmpty => _hideEmptyValue;
  set _hideEmpty(bool v) {
    _hideEmptyValue = v;
    _coreStale = true;
  }

  bool _syncFailed = false;
  final AppState _app = AppState();

  /// REQ-ROOM-028: selected folder to narrow the list to (null = all folders).
  String? _folderFilterValue;
  String? get _folderFilter => _folderFilterValue;
  set _folderFilter(String? v) {
    _folderFilterValue = v;
    _coreStale = true;
  }

  /// REQ-ROOM-003: manual drag-to-reorder mode (persisted order always
  /// applies once set; this only toggles whether it overrides the
  /// recency/unread/favourite sort below).
  bool _manualOrderValue = false;
  bool get _manualOrder => _manualOrderValue;
  set _manualOrder(bool v) {
    _manualOrderValue = v;
    _coreStale = true;
  }

  // Backend notifications are coalesced: a server posting bursts of messages
  // makes the backend notify hundreds of times a minute, and each one used to
  // rebuild the whole list and re-arm the new-activity SnackBar.
  static const Duration dataWindow = Duration(milliseconds: 250);
  static const Duration dataMaxWait = Duration(seconds: 1);
  // Signature of what the rows show at the last applied update; an update
  // that leaves it unchanged does not call setState.
  int? _lastRoomsSig;

  /// REQ-MISC-003 (FC #784, "Allow disabling user status segment in chat
  /// list"): direct-chat roomId -> the OTHER member's last-known presence
  /// ('online'/'unavailable'/'offline'), the same local-cache-only signal
  /// (REQ-CHAT-060's `barechat_get_presence`, no network round trip) the
  /// message-bubble sender-avatar dot already uses — this just surfaces it
  /// one level up, on the chat-list row for a 1:1 conversation.
  final Map<String, String> _dmPresence = {};
  DateTime? _lastDmPresenceLoad;

  // The chat list is the Rust core's (ChatListModel): which rooms show, their
  // order, sections, unread and mention flags and the badge counts. This
  // screen hands it the user's choices ([_coreConfig]) and draws the answer.
  ChatListState _core = ChatListState.empty;
  Map<String, ChatListRowView> _rowById = const {};
  List<BCRoom> _shown = const [];
  bool _coreStale = true;
  String? _coreKey;

  Map<String, dynamic> _coreConfig() => chatListConfigJson(
    filter: _filter.name,
    query: _searchQuery,
    folder: _folderFilter,
    hideEmptySpaces: _hideEmpty,
    manualOrder: _manualOrder,
    customOrder: _app.customOrder,
    manuallyUnread: _app.unreadRooms,
    folders: _app.roomFolders,
    autoAcceptInvites: _app.boolOf(SettingKeys.autoAcceptInvites),
    hideRead: _app.boolOf(SettingKeys.hideRead),
    hideLowPriority: _app.boolOf(SettingKeys.hideLowPrio),
    autoArchiveDays: _app
        .doubleOf(SettingKeys.autoArchiveInactiveDays)
        .round(),
  );

  /// The signed-in account's own core, when this list shows it (no injected
  /// room list) and it has a session; null otherwise.
  RustSdkBackend? get _accountCore {
    if (widget.rooms != null) return null;
    try {
      final Object b = _backend.backend;
      return b is RustSdkBackend && b.isAvailable && _backend.userId != null
          ? b
          : null;
    } catch (_) {
      return null;
    }
  }

  int _roomsSignature();

  /// What the core's answer depends on that [_coreConfig] does not carry:
  /// the rooms (as [_roomsSignature] sees them, plus the fields the core reads
  /// that the signature leaves out) and the signed-in user.
  String _coreInputKey(String cfg) =>
      '$cfg|${_backend.userId}|${_roomsSignature()}|'
      '${Object.hashAll([for (final r in rooms) Object.hash(r.isSpace, r.isLowPriority, r.joinedAtTime, r.topic)])}';

  /// Whether the core was asked since the last backend notification: a build
  /// between a notification and its coalesced apply already took the answer.
  bool _coreReadSinceNotify = false;

  /// Armed while the core answered "busy" (a sync worker holds its model).
  Timer? _coreRetry;

  /// How soon a busy core is asked again.
  static const Duration _coreRetryDelay = Duration(milliseconds: 250);

  /// purpose: Ask the core again after a "busy" answer: the list drawn then
  ///   came from the room list, and no backend notification need follow.
  void _retryCoreLater() {
    _coreRetry ??= Timer(_coreRetryDelay, () {
      _coreRetry = null;
      if (mounted) setState(() => _coreStale = true);
    });
  }

  /// Armed for [dataMaxWait] after rows changed place: until it fires, room
  /// data alone does not reorder the list again, whatever asked for a build.
  /// The reader's own choices apply at once.
  Timer? _orderHold;
  bool _heldUpdate = false;
  String? _choices;

  void _releaseOrderHold() {
    _orderHold = null;
    if (!_heldUpdate || !mounted) return;
    _heldUpdate = false;
    setState(() => _coreStale = true);
  }

  /// Asks the core for the list under the current choices and takes the answer.
  void _recomputeCore() {
    _coreStale = false;
    _coreReadSinceNotify = true;
    final cfg = jsonEncode(_coreConfig());
    final choices = '$cfg|${_backend.userId}';
    if (_orderHold != null && choices == _choices) {
      _heldUpdate = true;
      return;
    }
    _choices = choices;
    _heldUpdate = false;
    final list = rooms;
    _coreKey = _coreInputKey(cfg);
    Map<String, dynamic>? answer;
    final live = _accountCore;
    if (live != null) {
      try {
        answer = live.chatListStateNow(cfg);
      } catch (e) {
        debugPrint('BCChatList: core chat list unavailable, computing from the room list: $e');
        if (e is CoreError && e.message.endsWith('busy')) _retryCoreLater();
      }
    }
    try {
      answer ??= RustSdkBackend.chatListCompute(
        jsonEncode([for (final r in list) chatListRowJson(r)]),
        _backend.userId ?? '',
        cfg,
      );
    } catch (e) {
      debugPrint('BCChatList: chat list computation failed: $e');
    }
    _core = answer == null ? ChatListState.empty : ChatListState.fromJson(answer);
    final byId = {for (final r in list) r.id: r};
    _rowById = {for (final v in _core.all) v.id: v};
    final before = _shown;
    _shown = [
      for (final v in _core.all)
        if (byId[v.id] != null) byId[v.id]!,
    ];
    final moved = movedRows(
      [for (final r in before) r.id],
      [for (final r in _shown) r.id],
    );
    if (moved > 0) {
      PerfTrace.event('chatlist-row-reorder', n: moved);
      _orderHold?.cancel();
      _orderHold = Timer(dataMaxWait, _releaseOrderHold);
    }
  }

  /// purpose: Count the rows that changed place between two shown orders.
  /// input: room ids in display order, before and after.
  /// output: how many of the rooms present in both stand in another position
  ///   among those common rooms; a room that only appeared or left moves none.
  /// sideEffects: none.
  static int movedRows(List<String> before, List<String> after) {
    final kept = after.toSet();
    final old = [
      for (final id in before)
        if (kept.contains(id)) id,
    ];
    final common = old.toSet();
    var i = 0;
    var moved = 0;
    for (final id in after) {
      if (common.contains(id) && old[i++] != id) moved++;
    }
    return moved;
  }

  /// Marks the core state stale when the rooms, the user's choices or the
  /// settings it was computed from changed since. Called at the top of build.
  void _refreshCoreIfInputsChanged() {
    if (_coreStale) return;
    if (_coreKey != _coreInputKey(jsonEncode(_coreConfig()))) {
      _coreStale = true;
    }
  }

  ChatListState get _coreState {
    if (_coreStale) _recomputeCore();
    return _core;
  }

  /// The rooms the list shows, in display order: invites, favourites, active,
  /// inactive.
  List<BCRoom> get _filteredRooms {
    _coreState;
    return _shown;
  }

  /// See [BCChatList.rooms]'s doc comment for what this DI seam is for.
  /// Every internal room-list read in this file goes through this getter —
  /// never `_backend.rooms` directly — so a test-supplied list is honored
  /// consistently across filtering, filter-chip/app-bar counts, and unread
  /// aggregation, not just the list body itself. Defaults to the real
  /// backend singleton's live room list, unchanged from before this seam
  /// existed.
  /// The backend's startup-progress reader, when it has one.
  StartupProgressSource? get _startupSource {
    try {
      final Object b = _backend.backend;
      return b is StartupProgressSource ? b : null;
    } catch (_) {
      return null;
    }
  }

  List<BCRoom> get rooms => widget.rooms ?? _backend.rooms;

  // REQ-ROOM-007: a space is "unread" if it or any of its (recursive)
  // children has unread activity; the core decides, per shown row.
  bool _isUnread(BCRoom room) {
    _coreState;
    return _rowById[room.id]?.unread ?? false;
  }

  int _notificationCountFor(BCRoom room) {
    _coreState;
    return _rowById[room.id]?.notificationCount ?? room.notificationCount;
  }

  bool _isMention(BCRoom room) {
    _coreState;
    return _rowById[room.id]?.mention ?? false;
  }

  int get _unreadCount => _coreState.counts.unreadRooms;

  // REQ-ROOM-032 (#2892): 0 while auto-accept is on (the core's count).
  int get _inviteCount => _coreState.counts.invites;

  int get _totalUnread => _coreState.counts.totalNotifications;

  String _filterDisplayName(L10n l10n, BCChatFilter f) {
    switch (f) {
      case BCChatFilter.all:
        return l10n.all;
      case BCChatFilter.unread:
        return l10n.unread;
      case BCChatFilter.invites:
        return l10n.chatListInvitesTooltip;
      case BCChatFilter.spaces:
        return l10n.chatViewSpacesTooltip;
      case BCChatFilter.direct:
        return l10n.chatListFilterDirect;
      case BCChatFilter.groups:
        return l10n.groups;
      case BCChatFilter.mentions:
        return l10n.chatListFilterMentions;
      case BCChatFilter.fav:
        return l10n.chatListFilterFav;
      case BCChatFilter.archived:
        return l10n.chatListArchivedBadge;
      case BCChatFilter.muted:
        return l10n.chatListMutedBadge;
    }
  }

  Future<void> _refresh() async {
    // DI seam: a test-injected room list has no live session to sync, so
    // stopSync/startSync are no-ops on the real backend and their FFI poll
    // timer would leak past pumpAndSettle — same reasoning as the initState
    // guard above. Skip the real sync path entirely when rooms are injected.
    if (widget.rooms != null) {
      setState(() {
        _syncError = null;
        _syncFailed = false;
        _syncing = false;
      });
      return;
    }
    _backend.stopSync();
    setState(() {
      _syncError = null;
      _syncFailed = false;
      _syncing = true;
    });
    try {
      await _backend.startSync();
      if (mounted)
        setState(() {
          // Starting the loop is not a server answer: the "Synced" time and
          // the failure flag follow the poll results (onSync/onSyncError).
          _syncing = false;
        });
    } catch (e) {
      if (mounted)
        setState(() {
          _syncError = e.toString();
          _syncFailed = true;
          _syncing = false;
        });
    }
  }
}

// ---------------------------------------------------------------------------
// Room actions
// ---------------------------------------------------------------------------
/// Rooms marked read at once by "mark all read"; same bound as the
/// chat-list preview work (SyncUsecase.kRoomWorkConcurrency, which is
/// test-visible only and so not referenced here).
const int _kMarkReadConcurrency = 8;

mixin RoomActions on BCChatListState {
  Future<void> _markUnread(BCRoom room) async {
    await _app.toggleUnread(room.id);
    // Mirror the flag server-side so unread state survives other devices.
    // Genuinely fine to swallow beyond logging: the local flag toggled just
    // above is the actual source of truth for what this device shows next,
    // so the snackbar below stays true regardless of this call's outcome —
    // only *other* devices could disagree, which is a smaller, quieter
    // failure mode than telling this user their own tap did nothing.
    try {
      await _backend.setUnreadFlag(room.id, _app.unreadRooms.contains(room.id));
    } catch (e) {
      debugPrint('BCChatListPage: setUnreadFlag(${room.id}) mirror failed: $e');
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _app.unreadRooms.contains(room.id)
              ? L10n.of(context).chatListRoomMarkedUnread(
                  room.trustedName ?? L10n.of(context).roomDirectoryFallbackName,
                )
              : L10n.of(context).chatListRoomMarkedRead(
                  room.trustedName ?? L10n.of(context).roomDirectoryFallbackName,
                ),
        ),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  /// Mark every room read: clear manual unread flags and send read receipts.
  Future<void> _markAllRead() async {
    await _app.clearUnreadRooms();
    // REQ-CHAT-085: rooms run together, at most _kMarkReadConcurrency at a
    // time; a failure in one room does not stop the rest but is counted.
    var failed = 0;
    await forEachBounded(
      rooms.where((r) => r.membership == BCMembership.join).toList(),
      _kMarkReadConcurrency,
      (room) async {
        final eventId = room.latestEvent?.id;
        try {
          if (eventId != null && eventId.isNotEmpty) {
            await _backend.markRead(room.id, eventId);
          }
          await _backend.setUnreadFlag(room.id, false);
        } catch (e) {
          failed++;
          debugPrint('BCChatListPage: mark read failed for ${room.id}: $e');
        }
      },
    );
    if (!mounted) return;
    final l10n = L10n.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          failed == 0
              ? l10n.chatListAllMarkedAsRead
              : l10n.chatListMarkAllReadFailed(failed),
        ),
        duration: Duration(seconds: failed == 0 ? 1 : 4),
      ),
    );
  }

  void _showShortcuts() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => const ChatListShortcutsSheet(),
    );
  }

  /// Long-press on a room: mute / mark-unread context actions (FC #2563, #63).
  void _showRoomMenu(BCRoom room) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        // A modal sheet is capped at 9/16 of the screen height: scroll when
        // the items do not fit (short windows, landscape phones).
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: room.isMuted
                  ? const Icon(Icons.notifications)
                  : const Icon(Icons.notifications_off),
              title: Text(
                room.isMuted
                    ? L10n.of(context).chatListUnmuteRoom
                    : L10n.of(context).chatListMuteRoom,
              ),
              subtitle: Text(
                L10n.of(context).chatListStopNotificationsFor(
                  room.trustedName ?? L10n.of(context).chatListThisRoomFallback,
                ),
              ),
              onTap: () {
                Navigator.pop(ctx);
                storeChoice(context, () => _app.setMuted(room.id, !room.isMuted));
              },
            ),
            ListTile(
              leading: Icon(
                _app.isMentionsOnly(room.id)
                    ? Icons.alternate_email
                    : Icons.alternate_email_outlined,
              ),
              title: Text(L10n.of(context).chatViewMentionsOnlyItem),
              subtitle: Text(L10n.of(context).chatListMentionsOnlySubtitle),
              trailing: Checkbox(
                value: _app.isMentionsOnly(room.id),
                onChanged: (v) {
                  Navigator.pop(ctx);
                  storeChoice(context, () => _app.setMentionsOnly(room.id, v ?? false));
                },
              ),
            ),
            ListTile(
              leading: Icon(
                _app.unreadRooms.contains(room.id)
                    ? Icons.mark_email_read
                    : Icons.mark_email_unread,
              ),
              title: Text(
                _app.unreadRooms.contains(room.id)
                    ? L10n.of(context).markAsRead
                    : L10n.of(context).chatListMarkAsUnread,
              ),
              onTap: () {
                Navigator.pop(ctx);
                _markUnread(room);
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(L10n.of(context).chatListMoveToFolderTitle),
              subtitle: Text(_app.folderOf(room.id) ?? L10n.of(context).chatListNotInFolder),
              onTap: () {
                Navigator.pop(ctx);
                _moveToFolder(room);
              },
            ),
            // REQ-ROOM-029: the only UI affordance that actually calls
            // AppState.setLowPriority — without this, "hideLowPrio" in Theme
            // settings had nothing to hide, since no room could ever be
            // marked low-priority from within the app.
            ListTile(
              leading: Icon(
                room.isLowPriority ? Icons.label : Icons.label_outline,
              ),
              title: Text(
                room.isLowPriority
                    ? L10n.of(context).chatListRemoveFromLowPriority
                    : L10n.of(context).chatListMarkAsLowPriority,
              ),
              subtitle: Text(L10n.of(context).chatListLowPrioritySubtitle),
              onTap: () {
                Navigator.pop(ctx);
                _app.setLowPriority(room.id, !room.isLowPriority);
              },
            ),
            // REQ-ROOM-030/REQ-FIND-009: the only UI affordance that actually
            // calls AppState.setArchived — without this, the "Archived" filter
            // chip below would have nothing to ever show, since no room could
            // be archived from within the app.
            ListTile(
              leading: Icon(
                room.isArchived
                    ? Icons.unarchive_outlined
                    : Icons.archive_outlined,
              ),
              title: Text(
                room.isArchived
                    ? L10n.of(context).chatListUnarchive
                    : L10n.of(context).archive,
              ),
              subtitle: Text(
                room.isArchived
                    ? L10n.of(context).chatListUnarchiveSubtitle
                    : L10n.of(context).chatListArchiveSubtitle,
              ),
              onTap: () {
                Navigator.pop(ctx);
                _app.setArchived(room.id, !room.isArchived);
              },
            ),
          ],
          ),
        ),
      ),
    );
  }

  /// REQ-ROOM-028: assign/clear a room's folder. Reuses BCInputDialog so
  /// there's no bespoke folder-picker widget for a feature this contained;
  /// leaving the field empty removes the room from its current folder.
  Future<void> _moveToFolder(BCRoom room) async {
    final current = _app.folderOf(room.id) ?? '';
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => BCInputDialog(
        title: L10n.of(ctx).chatListMoveToFolderTitle,
        label: L10n.of(ctx).chatListFolderNameLabel,
        hint: current,
      ),
    );
    if (name == null) return;
    await _app.setRoomFolder(room.id, name);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          name.trim().isEmpty
              ? L10n.of(context).chatListRoomRemovedFromFolder(room.trustedName ?? 'Room')
              : L10n.of(context).chatListRoomMovedToFolder(room.trustedName ?? 'Room', name),
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Join / create / invite flows
// ---------------------------------------------------------------------------
mixin RoomJoining on BCChatListState {
  Future<void> _joinRoom() async {
    final alias = await showDialog<String>(
      context: context,
      builder: (ctx) => BCInputDialog(
        title: L10n.of(ctx).chatListJoinRoomMenuItem,
        label: L10n.of(ctx).chatListRoomIdOrAliasLabel,
        hint: '#room:server.org or !id:server.org',
      ),
    );
    if (alias == null || alias.isEmpty) return;
    try {
      await _backend.joinRoom(alias);
      await _refresh();
    } catch (e) {
      // FC #152: if join fails (e.g. restricted/knock-only room), offer to knock
      // 'joinDirect' (#join-direct): skip the knock-fallback dialog entirely.
      final direct = _app.boolOf('joinDirect');
      if (direct) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                L10n.of(
                  context,
                ).chatListCannotJoinDirectlySnackbar(e.toString()),
              ),
            ),
          );
        }
        return;
      }
      if (!mounted) return;
      final knock = await confirmDialog(
        context,
        title: L10n.of(context).chatListCannotJoinDirectlyTitle,
        message: L10n.of(
          context,
        ).chatListCannotJoinDirectlyMessage(e.toString()),
        confirmLabel: L10n.of(context).chatListRequestToJoin,
      );
      if (!knock) {
        if (mounted) showError(e);
      } else {
        try {
          await _backend.knockRoom(alias);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(L10n.of(context).chatListKnockSentMessage),
              ),
            );
            _refresh();
          }
        } catch (e2) {
          if (mounted) showError(e2);
        }
      }
    }
  }

  Future<void> _createDm() async {
    // REQ-FIND-011 (#1574): search by display name, not just a bare
    // "already know their exact Matrix ID" text field.
    final userId = await showDialog<String>(
      context: context,
      builder: (ctx) => BCUserSearchDialog(
        search: _backend.searchUserDirectory,
        resolveMxc: _backend.resolveMxc,
      ),
    );
    if (userId == null || userId.isEmpty) return;
    try {
      final roomId = await _backend.createRoom(
        isDm: true,
        inviteUserIds: [userId],
      );
      await _refresh();
      if (roomId != null && mounted) {
        context.go(
          roomLocation(roomId),
        ); // #1844: open DM on creation
      }
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  Future<void> _createRoom() async {
    final result =
        await showDialog<
          ({String name, String topic, List<String> invites, bool encrypt})
        >(
          context: context,
          builder: (ctx) => BCCreateRoomDialog(
            initialEncrypt: _app.boolOf(SettingKeys.encryptNewRoomsByDefault),
          ),
        );
    if (result == null) return;
    try {
      await _backend.createRoom(
        name: result.name,
        topic: result.topic.isNotEmpty ? result.topic : null,
        inviteUserIds: result.invites.isNotEmpty ? result.invites : null,
        encrypt: result.encrypt,
      );
      await _refresh();
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  /// Create a new space (REQ-ROOM-001) — same flow as _createRoom but
  /// through createSpace, which sets `creation_content.type: "m.space"`.
  Future<void> _createSpace() async {
    final result =
        await showDialog<({String name, String topic, List<String> invites})>(
          context: context,
          builder: (ctx) => const BCCreateSpaceDialog(),
        );
    if (result == null) return;
    try {
      final spaceId = await _backend.createSpace(
        name: result.name,
        topic: result.topic.isNotEmpty ? result.topic : null,
        inviteUserIds: result.invites.isNotEmpty ? result.invites : null,
      );
      await _refresh();
      if (spaceId != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).chatListSpaceCreated(result.name))),
        );
        setState(() => _filter = BCChatFilter.spaces);
        unawaited(_app.setRoomListFilter(BCChatFilter.spaces.name));
      }
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  void _showInviteInfo(BCRoom room) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(room.trustedName ?? L10n.of(context).chatListRoomInviteTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (room.topic != null && room.topic!.isNotEmpty)
              Text(
                L10n.of(context).chatListInviteTopic(room.topic!),
                style: const TextStyle(fontSize: 13),
              ),
            const SizedBox(height: 8),
            Text(L10n.of(context).roomSettingsRoomIdLabel(room.id), style: const TextStyle(fontSize: 12)),
            if (room.memberCount > 0)
              Text(
                L10n.of(context).chatListInviteMembers(room.memberCount),
                style: const TextStyle(fontSize: 12),
              ),
            if (room.latestEvent?.senderId != null)
              Text(
                L10n.of(context).chatListInvitedBy(inviterLabel(room, _app.nicknames)),
                style: const TextStyle(fontSize: 12),
              ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _declineInvite(room);
                  },
                  child: Text(L10n.of(context).decline),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(L10n.of(context).chatListPreviewRoom(room.displayName))),
                    );
                  },
                  child: Text(L10n.of(context).previewLabel),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _acceptInvite(room);
                  },
                  child: Text(L10n.of(context).accept),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _acceptInvite(BCRoom room) async {
    try {
      await _backend.joinRoom(room.id);
      await _refresh();
    } catch (e) {
      // The cause goes to the log; the user gets words, never the raw text.
      debugPrint('accept invite ${room.id} failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).inviteAcceptFailed)),
      );
    }
  }

  Future<void> _declineInvite(BCRoom room) async {
    try {
      await _backend.leaveRoom(room.id);
      await _refresh();
    } catch (e) {
      if (mounted) showError(e);
    }
  }
}

class BCChatListController extends BCChatListState
    with RoomActions, RoomJoining {
  final _searchFocusNode = FocusNode();
  Timer? _searchDebounce;
  bool _showScrollTop = false;

  // REQ-FIND-005 (#57): "Tab moves focus between search results" for the
  // chat-list search — this list had no keyboard-navigable
  // highlighted-index concept at all before (unlike in-chat search, which
  // already had a "jump to next/former match" mechanism from Enter/the
  // counter's arrow buttons to hook Tab into). Mirrors chat_view.dart's
  // _searchMatchIndex/_highlightedId/_highlightTimer pattern for message
  // search matches, applied to room tiles instead.
  int _roomSearchMatchIndex = 0;
  String? _highlightedSearchRoomId;
  Timer? _roomHighlightTimer;

  @override
  void initState() {
    super.initState();
    // Ids hidden with "Delete for me" must stay out of the preview after a
    // restart too.
    HiddenMessages.loadAll(SharedPreferences.getInstance).then((_) {
      if (mounted) setState(() {});
    }).catchError((_) {});
    if (!(widget.isLoggedIn ?? _backend.isLoggedIn)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Without a session: the shell of the user who chose to go on without
        // an account, else the sign-in form.
        if (mounted) {
          context.go(AppState().localMode ? localHomeRoute : '/bc/login');
        }
      });
      return;
    }
    _backend.addListener(_onData);
    _syncOkSub = _backend.onSync.listen((r) {
      if (!mounted) return;
      // Local re-emissions of the room list (preview hydration, join
      // marks) carry no server batch token and are not a server answer:
      // they must neither stamp "Synced" nor clear a failed sync. They
      // still change the rows (a hydrated preview), so the list rebuilds.
      if (r.nextBatch.isEmpty) {
        setState(() {});
        return;
      }
      setState(() {
        _lastSync = DateTime.now();
        _syncFailed = false;
      });
    });
    _syncErrSub = _backend.onSyncError.listen((_) {
      if (!mounted) return;
      setState(() {
        _syncFailed = true;
        _initialLoading = false;
      });
    });
    // Test-injected room list (widget.rooms != null): never treat it as
    // "still loading" and never kick off a real backend sync below — there
    // is no live session behind a test-supplied list, so `rooms.isEmpty`
    // here deliberately still reads the untouched real `_backend.rooms`
    // (which stays whatever the DI seam's default production behavior always
    // was), not the DI-aware `rooms` getter used everywhere else in this file.
    _initialLoading = widget.rooms == null && _backend.rooms.isEmpty;
    // REQ-ROOM-003/028: restore the persisted "manual order" toggle and
    // room-list category filter so a selection made before the app was
    // closed is still in effect on this cold start, rather than always
    // reverting to the recency sort / "all" filter.
    _manualOrder = _app.manualOrder;
    _filter =
        BCChatFilter.values.asNameMap()[_app.roomListFilter] ??
        BCChatFilter.all;
    _dropSpacesFilterWhenNoSpaces();
    _dropInvitesFilterWhenNoInvites(coldStart: true);
    unawaited(_loadInactiveExpanded());
    _searchCtrl.addListener(() {
      _searchDebounce?.cancel();
      _searchDebounce = Timer(const Duration(milliseconds: 250), () {
        if (mounted) {
          setState(() {
            _searchQuery = _searchCtrl.text;
            _roomSearchMatchIndex = 0;
          });
        }
      });
    });
    _searchFocusNode.onKeyEvent = (node, event) {
      if (event.logicalKey == LogicalKeyboardKey.escape &&
          event is KeyDownEvent) {
        if (_searchQuery.isNotEmpty) {
          _clearSearch();
        } else {
          _searchFocusNode.unfocus();
        }
        return KeyEventResult.handled;
      }
      // REQ-FIND-005 (#57): Tab/Shift-Tab cycles the keyboard highlight
      // through the current search results instead of falling through to
      // Flutter's default focus traversal (which would tab away to
      // whatever unrelated widget happens to be next in the tree — a
      // filter chip, the FAB, etc. — not "the next result").
      final action = searchTabAction(
        isTabKeyDown:
            event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.tab,
        hasMatches: _searchQuery.isNotEmpty && _filteredRooms.isNotEmpty,
        shiftPressed: HardwareKeyboard.instance.isShiftPressed,
      );
      switch (action) {
        case SearchTabAction.ignore:
          return KeyEventResult.ignored;
        case SearchTabAction.next:
          _jumpToNextSearchRoom();
          return KeyEventResult.handled;
        case SearchTabAction.previous:
          _jumpToPreviousSearchRoom();
          return KeyEventResult.handled;
      }
    };
    scrollController.addListener(() {
      final show = scrollController.offset > 200;
      if (show != _showScrollTop && mounted) {
        setState(() => _showScrollTop = show);
      }
    });
    _app.addListener(_onAppState);
    // Wire push: UnifiedPush init + notification tap → open room (single instance)
    _app.push.onNotificationTap = onChatTapById;
    _app.push.onPushUnavailable = _showPushUnavailableDialog;
    // Reminders the agent set go back on the clock once the plugin is ready.
    _app.push.init().whenComplete(AgentReminders.instance.restore);
    // Same reasoning as `_initialLoading` above: a test-injected room list
    // has no live session to sync, so this must never fire a real
    // `_backend.startSync()` FFI call regardless of whether the injected
    // list happens to be empty (that's exactly the scenario the empty-state
    // widget test below exercises).
    // Not while a sync is already running: right after sign-in the login form
    // has started it (fromLogin), and `_refresh` would stop and restart it,
    // aborting the first whole-account request in the core and losing the
    // fromLogin backlog guard. The list fills from that sync's first batch.
    if (widget.rooms == null &&
        _backend.rooms.isEmpty &&
        !_backend.isSyncRunning) {
      _refresh();
    }
    // Show What's New once after an update (FC #2322).
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowWhatsNew());
  }

  /// The persisted filter can name a category the account has none
  /// of. Measured on a running client: one joined room, prefs
  /// `room_list_filter='spaces'`, no spaces — the list opened on the spaces
  /// filter and showed "Showing 0 of 1" / "No spaces yet", stranding the only
  /// room the user had, with no spaces view to fall back to.
  ///
  /// The preference itself is legitimate user state (REQ-ROOM-028) and is
  /// deliberately NOT rewritten: only the view falls back to "all" while the
  /// filter's subject does not exist. The moment a space exists the spaces
  /// view is restored — deterministically, on every cold start, not just
  /// until the next manual switch. Evaluated on restore AND on every backend
  /// data update, because the room list may load after initState.
  void _dropSpacesFilterWhenNoSpaces() {
    if (_filter == BCChatFilter.spaces &&
        rooms.isNotEmpty &&
        !rooms.any((r) => r.isSpace)) {
      _filter = BCChatFilter.all;
    }
  }

  // START_CHAT_LIST_DROP_INVITES_FILTER
  // purpose: Leave the "Invites" filter for "All" once no invite is pending,
  //   so a room the user just joined is not hidden behind an empty view.
  // input: coldStart -- true when the restored filter may be checked (initState
  //   and backend data updates); false for plain widget updates.
  // output: none; may set [_filter] to all and persist it via AppState.
  // sideEffects: calls AppState.setRoomListFilter('all') when it switches;
  //   updates [_lastInviteCount] and [_invitesRestoreChecked].
  // REQ-FIND-017: unlike the spaces fallback the pref IS rewritten: an Invites
  // filter with nothing to invite is not a choice worth keeping. Triggers are
  // only a >0 to 0 invite-count transition and the one-time check of the
  // restored filter once rooms are loaded; a user who taps the Invites chip
  // while the count is already 0 keeps their empty view, and a new invite never
  // flips the list back to Invites.
  void _dropInvitesFilterWhenNoInvites({required bool coldStart}) {
    final now = _inviteCount;
    final prev = _lastInviteCount;
    _lastInviteCount = now;
    var drop = false;
    if (coldStart && !_invitesRestoreChecked && rooms.isNotEmpty) {
      _invitesRestoreChecked = true;
      drop = true;
    }
    if (prev != null && prev > 0) drop = true;
    if (drop && _filter == BCChatFilter.invites && now == 0) {
      _filter = BCChatFilter.all;
      unawaited(_app.setRoomListFilter(BCChatFilter.all.name));
    }
  }
  // END_CHAT_LIST_DROP_INVITES_FILTER

  Future<void> _loadInactiveExpanded() async {
    try {
      final p = await SharedPreferences.getInstance();
      final v = p.getBool(_inactiveExpandedPref) ?? false;
      if (mounted && v != _inactiveExpanded) {
        setState(() => _inactiveExpanded = v);
      }
    } catch (e) {
      debugPrint('BCChatList: _loadInactiveExpanded failed: $e');
    }
  }

  Future<void> _setInactiveExpanded(bool v) async {
    setState(() => _inactiveExpanded = v);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_inactiveExpandedPref, v);
    } catch (e) {
      debugPrint('BCChatList: persisting inactive section failed: $e');
    }
  }

  void _onAppState() {
    // REQ-ROOM-010: a "Spaces" button elsewhere (e.g. BCChatView's app bar)
    // can request this already-mounted room list jump straight to the
    // Spaces filter, regardless of whichever filter was selected before —
    // see AppState.requestFilterJump's doc comment for why this is a
    // separate, one-shot signal rather than reusing `roomListFilter`.
    final jump = _app.consumePendingFilterJump();
    if (jump != null) {
      final f = BCChatFilter.values.asNameMap()[jump];
      if (f != null) {
        _filter = f;
        unawaited(_app.setRoomListFilter(f.name));
      }
    }
    _coreStale = true;
    _rows.clear();
    if (mounted) setState(() {});
  }

  /// Show What's New once per version bump (FC #2322) — but NEVER on a
  /// genuine first install (REQ-MISC-029). `seen == null` means this
  /// SharedPreferences key has never been written on this install, which is
  /// exactly the "brand new user" case: there is no PREVIOUS version for
  /// today's build to have added anything relative to, so the entire
  /// historical feature list has nothing to announce. Before this fix,
  /// `seen == current` was the only early-return, so `null` (first install)
  /// fell through exactly like a real version bump and opened the sheet
  /// showing every one-time feature ever shipped as if it were new.
  Future<void> _maybeShowWhatsNew() async {
    try {
      final p = await SharedPreferences.getInstance();
      final seen = p.getString('whats_new_seen_version');
      // REQ-PLAT-036: use the real, dynamically-derived app version instead
      // of a hardcoded literal that would silently go stale on every
      // version bump (FC #2493/#2509).
      final current = await PlatformInfos.getVersion();
      if (seen == current) return;
      final isGenuineFirstInstall = seen == null;
      await p.setString('whats_new_seen_version', current);
      if (!isGenuineFirstInstall &&
          releaseNotesFor(current).isNotEmpty &&
          mounted) {
        context.push('/bc/whatsnew');
      }
    } catch (e) {
      // Purely cosmetic ("show the What's New sheet once per version") —
      // a failure here costs nothing but a missed one-time announcement,
      // and will simply retry next launch since the "seen" flag was never
      // written. Diagnostic only.
      debugPrint('BCChatListPage: _maybeShowWhatsNew failed: $e');
    }
  }

  /// Open a room from a notification tap (payload = room id[, eventId]).
  /// #41/#117/#210/#636 (REQ-PUSH-001): when the tapped notification named a
  /// specific event, thread it through as a query param so BCChatView can
  /// scroll to and highlight it once loaded (see
  /// BCChatViewController._maybeJumpToNotificationEvent) — otherwise the
  /// room opens but always lands on the newest message regardless of which
  /// one the notification was actually about.
  void onChatTapById(String roomId, [String? eventId]) {
    if (!mounted) return;
    final target = eventId == null || eventId.isEmpty
        ? roomLocation(roomId)
        : roomLocation(
            roomId,
            suffix: '?event=${Uri.encodeQueryComponent(eventId)}',
          );
    context.go(target);
  }

  /// purpose: "Push not available" dialog with a persisted "do not show
  /// again" choice (#2320/#2374) — shown once when no UnifiedPush
  /// distributor could be found on this device.
  void _showPushUnavailableDialog() {
    // START_PUSH_UNAVAILABLE_ONCE
    // purpose: Show the push-unavailable dialog once per install and persist
    //   dismissal so later cold starts do not repeat it.
    // contract: Mark dismissed before showing so repeated callback/cold-start
    //   invocations cannot stack dialogs while this one is visible.
    // invariant: Once invoked, the dialog is not shown again on later starts
    //   (persisted by AppState) unless the flag is cleared.
    // nonGoals: This does not request notification permission; it only reports
    //   that UnifiedPush is unavailable on the device.
    // errors: No throw; if not mounted the dialog is skipped but the flag is
    //   still persisted so the prompt is not repeated.
    if (_app.pushUnavailableDialogDismissed) return;
    _app.setPushUnavailableDialogDismissed(true);
    if (!mounted) return;
    showPushUnavailableDialog(context);
    // END_PUSH_UNAVAILABLE_ONCE
  }

  /// purpose: Present the push-unavailable dialog UI (the flag/dismissal
  ///   decision is handled by [_showPushUnavailableDialog]).
  /// contract: Caller must ensure the context is mounted.
  /// errors: None; dialog can be dismissed by the user.
  @visibleForTesting
  static void showPushUnavailableDialog(BuildContext context) {
    // START_PUSH_UNAVAILABLE_DIALOG_UI
    // purpose: Render the one-time push-unavailable explanation dialog.
    // invariant: UI only; persistence of "shown once" lives in AppState.
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(L10n.of(context).pushNotificationsNotAvailable),
        content: Text(L10n.of(context).chatListPushUnavailableBody),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text(L10n.of(context).ok),
          ),
        ],
      ),
    );
    // END_PUSH_UNAVAILABLE_DIALOG_UI
  }

  @override
  void didUpdateWidget(BCChatList oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The injected room list (DI seam) changed: the same invite transition
    // rule as for a backend data update applies (REQ-FIND-017).
    if (widget.rooms != oldWidget.rooms) {
      _coreStale = true;
      _dropInvitesFilterWhenNoInvites(coldStart: false);
    }
  }

  @override
  void dispose() {
    _backend.removeListener(_onData);
    _syncOkSub?.cancel();
    _syncErrSub?.cancel();
    _app.removeListener(_onAppState);
    _data.cancel();
    _coreRetry?.cancel();
    _orderHold?.cancel();
    _searchDebounce?.cancel();
    _roomHighlightTimer?.cancel();
    scrollController.dispose();
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    _hostShell?.dispose();
    super.dispose();
  }

  late final _data = BurstCoalescer(
    _applyData,
    window: BCChatListState.dataWindow,
    maxWait: BCChatListState.dataMaxWait,
  );

  /// Backend notifications, coalesced (see [BurstCoalescer]).
  void _onData() {
    if (!mounted) return;
    _coreReadSinceNotify = false;
    _data.signal();
  }

  /// Cheap hash of everything a chat row shows (order, names, previews,
  /// unread counts, membership); equal hashes mean the list looks the same.
  int _roomsSignature() =>
      Object.hashAll([for (final r in rooms) _roomSignature(r)]);

  /// What one row shows of its room.
  int _roomSignature(BCRoom r) => Object.hash(
    r.id,
    r.name,
    r.avatarUrl,
    r.membership,
    r.notificationCount,
    r.highlightCount,
    r.unreadCount,
    r.hasNewMessages,
    r.isMarkedUnread,
    r.isEncrypted,
    r.latestEventTime,
    r.activityTime,
    r.latestEvent?.id,
    r.latestEvent?.body,
    r.latestEvent?.redacted,
    Object.hashAll(r.tags.entries.map((e) => Object.hash(e.key, e.value))),
    Object.hashAll(r.spaceChildren),
    Object.hash(
      r.displayName,
      r.isDirectChat,
      r.joinRule,
      r.memberCount,
      r.isMuted,
      r.isFavourite,
      r.isArchived,
      Object.hashAll(r.typingUserIds),
    ),
    Object.hash(
      r.latestEvent?.status,
      r.latestEvent?.senderId,
      r.latestEvent?.senderName,
      r.latestEvent?.messageType,
      r.latestEvent?.eventType,
      r.latestEvent?.formattedBody,
      r.latestEvent?.utdReason,
      r.latestEvent?.originServerTs,
    ),
  );

  void _applyData() {
    if (!_coreReadSinceNotify) _coreStale = true;
    // Rooms may have just arrived (first sync, a join): the restore in
    // initState ran against whatever was loaded then, so the vacuous-filter
    // check has to re-run here too — see _dropSpacesFilterWhenNoSpaces.
    _dropSpacesFilterWhenNoSpaces();
    _dropInvitesFilterWhenNoInvites(coldStart: true);
    final sig = _roomsSignature();
    if (_initialLoading || _syncError != null || sig != _lastRoomsSig) {
      _lastRoomsSig = sig;
      _traceScrollJump();
      setState(() {
        _initialLoading = false;
        _syncError = null;
      });
    }
    // Sync mute flags for any new rooms from the backend
    _app.refreshMuted();
    // REQ-MISC-003: fire-and-forget — local-cache-only calls (see
    // _maybeLoadDirectPresence's own doc comment), never blocks the sync
    // callback itself.
    unawaited(_maybeLoadDirectPresence());
    // In-app notification: room gained unread messages while on the list.
    // REQ-PUSH-002: see inAppNotificationText's doc comment for why this
    // is the only in-app substitute for the "app open" case, and why it
    // must show the sender's name.
    unawaited(_showBannerIfCoreSays());
  }

  /// purpose: A data update must not move the list under the reader: trace it
  ///   when the frame that shows the update leaves another scroll offset.
  /// input: none, called before the update is applied.
  /// output: none.
  /// sideEffects: a count-only trace line after the next frame when the offset
  ///   moved without the reader scrolling.
  void _traceScrollJump() {
    if (!scrollController.hasClients) return;
    final from = scrollController.offset;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scrollController.hasClients) return;
      final position = scrollController.position;
      final by = (position.pixels - from).abs().round();
      if (by > 0 && !position.isScrollingNotifier.value) {
        PerfTrace.event('chatlist-scroll-jump', n: by);
      }
    });
  }

  /// REQ-PUSH-002: asks the core whether this update of the list gets the
  /// in-app banner (it keeps the previous counts and the 4 s burst rule, and
  /// returns at most one room per update, so no timer is needed here) and, if
  /// it names a room, shows the SnackBar for it.
  Future<void> _showBannerIfCoreSays() async {
    final core = _accountCore;
    if (core == null) return;
    final Map<String, dynamic> answer;
    try {
      answer = await core.chatListBanner(
        jsonEncode([
          for (final r in rooms)
            {
              'id': r.id,
              'membership': r.membership.name,
              'is_muted': r.isMuted,
              'notification_count': r.notificationCount,
            },
        ]),
      );
    } catch (e) {
      debugPrint('BCChatList: core banner decision unavailable: $e');
      return;
    }
    final roomId = answer['room_id'];
    if (!mounted || roomId is! String) return;
    final room = rooms.where((r) => r.id == roomId).firstOrNull;
    if (room == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          inAppNotificationText(
            room,
            newMessageLabel: L10n.of(context).chatViewNewMessageTooltip,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: L10n.of(context).open,
          onPressed: () => onChatTap(room),
        ),
      ),
    );
  }

  /// REQ-MISC-003 (FC #784): refreshes [_dmPresence] for the user's direct
  /// chats. Throttled to at most once every 15s — `getMembers`/`getPresence`
  /// are local-cache reads (no network round trip), but `_onData` can fire
  /// on every sync update, and presence realistically doesn't change that fast.
  /// Capped to the first 30 direct rooms, same limit/rationale as chat_view.dart's
  /// own per-member presence load (`_loadMemberPresence`) — bounds the
  /// number of FFI round trips per refresh regardless of how many DMs exist.
  Future<void> _maybeLoadDirectPresence() async {
    if (!_app.boolOf(SettingKeys.showOnlineStatusInChatList)) return;
    final now = DateTime.now();
    if (_lastDmPresenceLoad != null &&
        now.difference(_lastDmPresenceLoad!) < const Duration(seconds: 15)) {
      return;
    }
    _lastDmPresenceLoad = now;
    final myId = _backend.userId;
    final directRooms = rooms
        .where((r) => r.isDirectChat && r.membership == BCMembership.join)
        .take(30);
    // Bounded parallel, never one room after another: with a lazy-loaded
    // first sync the local store may have nobody for a room, and each such
    // room then costs one request.
    await forEachBounded(directRooms.toList(), _presenceConcurrency, (
      room,
    ) async {
      try {
        // Display only: the local store first (no request); the full read
        // only when the store has nobody yet.
        var members = await _backend.getMembersLocal(room.id);
        if (members.isEmpty) members = await _backend.getMembers(room.id);
        if (members.isEmpty) return;
        final other = members.firstWhere(
          (m) => m.userId != myId,
          orElse: () => members.first,
        );
        final presence = await _backend.getPresence(other.userId);
        if (!mounted) return;
        final state = presence?['presence']?.toString() ?? '';
        if (state.isNotEmpty && _dmPresence[room.id] != state) {
          setState(() => _dmPresence[room.id] = state);
        }
      } catch (e) {
        // Per-room presence is a nice-to-have status dot, not a fact the
        // user acts on — one room's lookup failing just leaves its dot
        // absent/stale rather than showing a wrong presence, and the other
        // rooms go on either way.
        debugPrint(
          'BCChatListPage: DM presence lookup failed for ${room.id}: $e',
        );
      }
    });
  }

  /// At most this many direct rooms are looked up at the same time.
  static const int _presenceConcurrency = 8;

  bool get _hasUnreadRooms {
    if (_app.unreadRooms.isNotEmpty) return true;
    return rooms.any((r) => r.notificationCount > 0 || r.hasNewMessages);
  }

  Future<void> _markAllReadButton() async {
    await _app.clearUnreadRooms();
    // REQ-CHAT-*: "All caught up" is a claim about server state (every room
    // marked read there too), not just the local unread flags cleared just
    // above. Swallowing per-room failures here used to show that claim
    // unconditionally, so a room whose markRead/setUnreadFlag call failed
    // would still tell the user it was handled — track failures and say so
    // instead of asserting something we didn't verify.
    var failedCount = 0;
    for (final room in rooms) {
      if (room.membership != BCMembership.join) continue;
      final eventId = room.latestEvent?.id;
      try {
        if (eventId != null && eventId.isNotEmpty) {
          await _backend.markRead(room.id, eventId);
        }
        await _backend.setUnreadFlag(room.id, false);
      } catch (e) {
        failedCount++;
        debugPrint(
          'BCChatListPage: mark-all-read failed for room ${room.id}: $e',
        );
      }
    }
    if (!mounted) return;
    setState(() {});
    final l10n = L10n.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          failedCount == 0
              ? l10n.chatListAllCaughtUp
              : l10n.chatListMarkAllReadPartialFailure(failedCount),
        ),
        duration: Duration(seconds: failedCount == 0 ? 1 : 3),
      ),
    );
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchCtrl.clear();
    setState(() {
      _searchQuery = '';
      _roomSearchMatchIndex = 0;
      _highlightedSearchRoomId = null;
    });
  }

  /// REQ-FIND-005 (#57): briefly tint the given room's tile and scroll
  /// roughly to it — same idea as chat_view.dart's
  /// `_scrollToEvent`/`_highlightedId` for in-chat search matches, just
  /// applied to room tiles. The scroll offset is a rough per-row-height
  /// estimate (this list mixes in section headers/dividers the plain
  /// `_filteredRooms` index doesn't account for), not a pixel-exact jump —
  /// the same level of precision `_scrollToEvent` already accepts for
  /// message search.
  void _highlightSearchRoom(String roomId) {
    setState(() => _highlightedSearchRoomId = roomId);
    final index = _filteredRooms.indexWhere((r) => r.id == roomId);
    if (index >= 0 && scrollController.hasClients) {
      final rowHeight = _app.boolOf(SettingKeys.compactMode) ? 56.0 : 76.0;
      scrollController.animateTo(
        (rowHeight * index).clamp(
          0.0,
          scrollController.position.maxScrollExtent,
        ),
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
    _roomHighlightTimer?.cancel();
    _roomHighlightTimer = Timer(const Duration(milliseconds: 2000), () {
      if (mounted) setState(() => _highlightedSearchRoomId = null);
    });
  }

  /// Jump to the next chat-list search match, wrapping to the first match
  /// once the last one is reached. Counterpart of [_jumpToPreviousSearchRoom].
  void _jumpToNextSearchRoom() {
    final matches = _filteredRooms;
    if (matches.isEmpty) return;
    final room = matches[_roomSearchMatchIndex % matches.length];
    _highlightSearchRoom(room.id);
    setState(
      () =>
          _roomSearchMatchIndex = (_roomSearchMatchIndex + 1) % matches.length,
    );
  }

  /// Jump to the previous chat-list search match, wrapping to the last
  /// match once the first one is reached. Counterpart of
  /// [_jumpToNextSearchRoom].
  void _jumpToPreviousSearchRoom() {
    final matches = _filteredRooms;
    if (matches.isEmpty) return;
    final index = (_roomSearchMatchIndex - 1 + matches.length) % matches.length;
    _highlightSearchRoom(matches[index].id);
    setState(() => _roomSearchMatchIndex = index);
  }

  Widget _searchBar() {
    final l10n = L10n.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      // REQ-PLAT-058 (second pass): `labelText` does put a stable name on this
      // field's own framework node -- measured, it survives typing once settled
      // -- but a real uiautomator pass on the chat list still reported the
      // EditText with an EMPTY content-desc, while the only named node in that
      // neighbourhood was the prefix icon's Tooltip. So on that platform a
      // label merged in from the decoration does not reach the node, and a
      // tooltip does. The same Tooltip therefore now wraps the field itself:
      // it stays ONE node (measured: no second text-field node appears, the
      // value and every action survive), and the name that demonstrably
      // reached the platform tree now belongs to the field.
      // REQ-PLAT-058 (device pass): the Tooltip around the FIELD was the
      // wrong carrier. A tooltip brings its own semantics node, so on Android
      // the name left the EditText and landed on a sibling View -- measured in
      // a uiautomator dump: the EditText's content-desc empty in every state,
      // the only named node next to it the prefix icon's tooltip. The field
      // keeps the name `labelText` already gives its own node, and the icon
      // keeps the tooltip, which is what the icon is for.
      // REQ-PLAT-058 (semantic-label pass): the decoration route is still not
      // the one that reaches the platform node -- measured on a fresh
      // uiautomator pass (TSV 460-a11y-search-{rest,focus,typed}): with
      // `labelText` alone the EditText's content-desc AND text are empty in
      // all three states, the "Поиск чатов (Ctrl+F)" name still living on the
      // prefix icon's own node. The route that demonstrably DOES put a name on
      // a field's Android node is the composer's (chat_input.dart): an
      // explicit `Semantics(label:)` folded into the field's own node by
      // `MergeSemantics` -- one text-field node, not a named wrapper around an
      // unnamed field, the name present in every state, the draft kept as the
      // node's value with setText/tap/focus intact. That shape wraps the
      // field below. `labelText` (the floating label) and the prefix icon's
      // tooltip are untouched, so the merged node's label is the semantic name
      // first, then the visible label; pins, behavior and layout unchanged.
      // The schema id `chatlist.search-field` sits on this same Semantics, so
      // scenarios find the field by it and it lands on the field's own node (the
      // Android EditText). It is NOT wrapped in MergeSemantics any more: an
      // identifier node merged up into a MergeSemantics parent trips the
      // framework's merge assertion (semantics.dart:4932) as soon as the clear
      // button appears on typing. The label route is unchanged: the same
      // `Semantics(label:)` carries the name onto the field's own node.
      child: Semantics(
          identifier: ChatlistIds.searchField,
          label: l10n.chatListSearchChatsSemantics,
          child: TextField(
            key: ChatlistKeys.searchField,
            controller: _searchCtrl,
            focusNode: _searchFocusNode,
            decoration: InputDecoration(
              // REQ-PLAT-058: `hintText` renders as a plain `Text` widget that
              // `InputDecorator`'s internal semantics-merging delegate folds into
              // this field's own accessible node as its `label` — but the hint
              // widget fades out and is removed once the field has content
              // (proven with a real widget test that pumps to full settle, not
              // just one frame: a single `pump()` right after `enterText` still
              // shows the old label because the fade animation hasn't finished,
              // which is a trap in its own right — `pumpAndSettle()` shows the
              // label really does go back to empty). At that point the real
              // android.widget.EditText node Android exposes carries no name of
              // its own again. `floatingLabelBehavior: .never` was tried and
              // rejected: it turns out to have the exact same disappears-once-
              // typed problem as `hintText`, since with `.never` the label sits
              // in the SAME on-screen slot as typed text and so is hidden once
              // there's content to avoid overlapping it — proven false by the
              // same pumpAndSettle check before this was corrected. `labelText`
              // with the DEFAULT (`.auto`) floating behavior is what actually
              // fixes it: the label floats above the field once focused or
              // non-empty instead of disappearing, verified stable after
              // `pumpAndSettle()` with real text entered. Test/barechat/
              // req_plat_058_android_node_names_test.dart falsifies this in both
              // directions. The one visible change: a small floating label now
              // appears above the field once it has focus or a query typed
              // (standard Material behavior); at rest (empty, unfocused — this
              // screen's default state) it looks exactly as before.
              labelText: l10n.chatListSearchRoomsHint,
              hintText: l10n.chatListSearchHint,
              prefixIcon: Tooltip(
                message: l10n.chatListSearchChatsTooltip,
                child: const Icon(Icons.search, size: 20),
              ),
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              contentPadding: const EdgeInsets.symmetric(vertical: 8),
              suffixIcon: _searchQuery.isNotEmpty
                  ? Tooltip(
                      message: l10n.clearSearch,
                      child: IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: _clearSearch,
                      ),
                    )
                  : null,
            ),
          ),
        ),
    );
  }

  Widget _searchSummary() {
    final l10n = L10n.of(context);
    final count = _filteredRooms.length;
    final mentions = _filteredRooms.where(_isMention).length;
    final base = count == 1
        ? l10n.chatListRoomsMatchingOne(_searchQuery)
        : l10n.chatListRoomsMatchingMany(count, _searchQuery);
    final text = mentions > 0
        ? '$base · ${mentions == 1 ? l10n.chatListMentionsCountOne : l10n.chatListMentionsCountMany(mentions)}'
        : base;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: withSemanticsId(
          ChatlistIds.searchSummary,
          Text(
            text,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  Widget _roomCountSummary() {
    final l10n = L10n.of(context);
    final count = _filteredRooms.length;
    final total = rooms.length;
    final filtered = _filter != BCChatFilter.all || _hideEmpty;
    // The total · unread counter lives in the AppBar title (the ONE place the
    // goal pins it); this meta line may only carry what the title cannot say:
    // how many rooms the active filter shows out of the total. One line, only
    // while a filter actually narrows the list.
    if (!filtered) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          l10n.chatListShowingRoomsOfTotal(count, total),
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  /// 'just now' / '5m ago' / '3h ago' / '2d ago', in the UI's own language.
  ///
  /// These four used to be Dart string literals here, which is why the room
  /// list's own snapshot carried the English "Synced just now · 05:21" on a
  /// Russian screen — the one hardcoded string the snapshot checker reported
  /// on this screen. The project already has localized relative-time keys
  /// (`justNow`, `minutesAgo`, `hoursAgo`, `daysAgo`); this is now their only
  /// caller on the chat list, and there is no English left to fall back on.
  String _relativeSyncTime(DateTime t) {
    final l10n = L10n.of(context);
    final diff = DateTime.now().difference(t);
    if (diff.inSeconds < 60) return l10n.justNow;
    if (diff.inMinutes < 60) return l10n.minutesAgo(diff.inMinutes);
    if (diff.inHours < 24) return l10n.hoursAgo(diff.inHours);
    return l10n.daysAgo(diff.inDays);
  }

  String _clockTime(DateTime t) {
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// The room list's ONE sync status line: when the last successful sync
  /// happened, next to the ⟳ that means "sync now".
  ///
  /// It is the only place this screen says anything about syncing. A second,
  /// always-true panel sat above it — "Synced rooms update live" — claiming a
  /// capability rather than a fact, restating what the ⟳ and this line already
  /// say; it is gone (see the sliver removed below).
  Widget _syncFooter(ThemeData theme) {
    final l10n = L10n.of(context);
    final errorColor = theme.colorScheme.error;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.sync,
            size: 13,
            color: _syncFailed
                ? errorColor
                : theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 4),
          if (_syncFailed)
            Tooltip(
              message: l10n.chatListSyncFailedTapRetryTooltip,
              child: InkWell(
                onTap: _refresh,
                borderRadius: BorderRadius.circular(4),
                child: Text(
                  l10n.chatListSyncFailedTapRetryLabel,
                  style: TextStyle(fontSize: 12, color: errorColor),
                ),
              ),
            )
          else
            Flexible(
              child: Tooltip(
                message: l10n.chatListLastSuccessfulSyncTooltip,
                child: Text(
                  l10n.chatListSyncedStatusAt(
                    _relativeSyncTime(_lastSync!),
                    _clockTime(_lastSync!),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// The switch-account sheet, as its own method so the app bar's
  /// Semantics wrapper can offer the same action the button does -- the two
  /// must not be able to drift apart.
  Future<void> _switchAccount() async {
    final l10n = L10n.of(context);
    final am = AccountManager();
    if (am.accounts.length < 2) {
      // Same route and call as the Add account button in Settings.
      context.push(addAccountRoute);
      return;
    }
    showAdaptiveSheet<void>(
      context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // The rows are dynamic (userId): each row carries the same id and a
            // scenario picks one by index, never by its text. The id sits on
            // the row itself, the thing that is tapped.
            Column(
                key: AccountSwitchKeys.accountSwitchRows,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < am.accounts.length; i++)
                    withSemanticsId(AccountSwitchIds.accountSwitchRows, ListTile(
                      leading: Icon(
                        am.activeIndex == i
                            ? Icons.check_circle
                            : Icons.circle_outlined,
                      ),
                      title: Text(am.accounts[i].userId),
                      onTap: () {
                        Navigator.pop(ctx);
                        // REQ-MISC-008 (FC #1647, "Switch account cause
                        // null value problem"): `switchTo` used to be
                        // fired-and-forgotten via a bare `.then(...)` with
                        // no error path at all — a failure partway (the
                        // old backend is disposed before the new
                        // account's own init even starts, so a genuine
                        // failure there can leave the app looking
                        // logged-out/null mid-transition) became an
                        // unhandled Future rejection instead of a visible,
                        // recoverable error. `catchError` shows it via
                        // this class's own ErrorHandler.showError instead
                        // of letting it vanish; `whenComplete` always
                        // refreshes afterward (success or failure) so the
                        // chat list reflects whatever the backend actually
                        // ended up in, rather than staying frozen on the
                        // pre-switch view. A successful
                        // switch has already started the new account's
                        // sync; a second [_refresh] would read every room
                        // again.
                        // The sync status shown is the old account's.
                        setState(() {
                          _syncError = null;
                          _syncFailed = false;
                          _lastSync = null;
                        });
                        am
                            .switchTo(i, backend: _backend)
                            .catchError((e) {
                              showError(e, label: mounted ? L10n.of(context).chatListSwitchAccountFailed : 'Could not switch account');
                            })
                            .whenComplete(() {
                              if (mounted && !_backend.isSyncRunning) {
                                _refresh();
                              }
                            });
                      },
                    )),
                ],
              ),
            withSemanticsId(
              AccountSwitchIds.accountSwitchAddAccount,
              ListTile(
                key: AccountSwitchKeys.accountSwitchAddAccount,
                leading: const Icon(Icons.person_add),
                title: Text(l10n.addAccount),
                onTap: () {
                  Navigator.pop(ctx);
                  context.push(addAccountRoute);
                },
              ),
            ),
            const Divider(),
            withSemanticsId(
              AccountSwitchIds.accountSwitchLogout,
              ListTile(
                key: AccountSwitchKeys.accountSwitchLogout,
                leading: const Icon(Icons.logout),
                title: Text(l10n.logout),
                onTap: () {
                  Navigator.pop(ctx);
                  _logout();
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterChips() {
    final invites = _inviteCount;
    final muted = rooms.where((r) => r.isMuted).length;
    final spaces = rooms.where((r) => r.isSpace).length;
    final direct = rooms.where((r) => r.isDirectChat && !r.isSpace).length;
    final groups = rooms.where((r) => !r.isDirectChat && !r.isSpace).length;
    final fav = rooms.where((r) => r.isFavourite).length;
    final archived = _coreState.counts.archived;
    final unread = _unreadCount;
    // BCChatFilter.all deliberately has no entry here: its chip label
    // already reads "All (N total)", and a 'Show all chats' tooltip only
    // restated that in different words — a second, synonymous accessible
    // name for the same chip (device accessibility-tree pass on
    // the Android test device). Every other filter's tooltip carries information the
    // label doesn't (e.g. "pending", "1:1 chats"), so those are unchanged.
    final l10n = L10n.of(context);
    final chipTooltips = {
      BCChatFilter.unread: l10n.chatListChipTipUnread,
      BCChatFilter.invites: l10n.chatListChipTipInvites,
      BCChatFilter.spaces: l10n.chatListChipTipSpaces,
      BCChatFilter.direct: l10n.chatListChipTipDirect,
      BCChatFilter.groups: l10n.chatListChipTipGroups,
      BCChatFilter.mentions: l10n.chatListChipTipMentions,
      BCChatFilter.muted: l10n.chatListChipTipMuted,
      BCChatFilter.fav: l10n.chatListChipTipFav,
      BCChatFilter.archived: l10n.chatListChipTipArchived,
    };
    final filterLabels = <BCChatFilter, String>{
      BCChatFilter.all: l10n.all,
      BCChatFilter.unread: l10n.unread,
      BCChatFilter.invites: l10n.chatListInvitesTooltip,
      BCChatFilter.spaces: l10n.chatViewSpacesTooltip,
      BCChatFilter.direct: l10n.chatListFilterDirect,
      BCChatFilter.groups: l10n.groups,
      BCChatFilter.mentions: l10n.chatListFilterMentions,
      BCChatFilter.fav: l10n.chatListFilterFav,
      BCChatFilter.archived: l10n.chatListArchivedBadge,
      BCChatFilter.muted: l10n.chatListMutedBadge,
    };
    String filterLabel(BCChatFilter x) =>
        filterLabels[x] ?? (x.name[0].toUpperCase() + x.name.substring(1));
    final texts = <BCChatFilter, String>{};
    final chips = BCChatFilter.values.map((f) {
      final selected = f == _filter;
      final icons = {
        BCChatFilter.all: Icons.all_inclusive,
        BCChatFilter.unread: Icons.markunread,
        BCChatFilter.invites: Icons.person_add,
        BCChatFilter.spaces: Icons.folder_outlined,
        BCChatFilter.direct: Icons.person_outline,
        BCChatFilter.groups: Icons.group_outlined,
        BCChatFilter.mentions: Icons.alternate_email,
        BCChatFilter.muted: Icons.notifications_off,
        BCChatFilter.fav: Icons.favorite,
        BCChatFilter.archived: Icons.archive_outlined,
      };
      final chipText = f == BCChatFilter.unread && unread > 0
          ? '${filterLabel(BCChatFilter.unread)} ($unread)'
          : f == BCChatFilter.invites && invites > 0
          ? l10n.chatListFilterInvitesTotal(invites)
          : f == BCChatFilter.muted && muted > 0
          ? '${filterLabel(BCChatFilter.muted)} ($muted)'
          : f == BCChatFilter.spaces && spaces > 0
          ? l10n.chatListFilterSpacesTotal(spaces)
          : f == BCChatFilter.direct && direct > 0
          ? l10n.chatListFilterDirectTotal(direct)
          : f == BCChatFilter.groups && groups > 0
          ? '${filterLabel(BCChatFilter.groups)} ($groups)'
          : f == BCChatFilter.archived && archived > 0
          ? '${filterLabel(BCChatFilter.archived)} ($archived)'
          : filterLabel(f);
      texts[f] = chipText;
      final chip = SizedBox(
        height: 48,
        child: FilterChip(
        // Scale down rather than clip when even a full-width row cannot hold
        // the label (long translation, large text scale).
        label: FittedBox(fit: BoxFit.scaleDown, child: Text(chipText)),
        avatar: f == BCChatFilter.fav && fav > 0
            ? Badge(
                label: Text('$fav'),
                isLabelVisible: true,
                child: Icon(icons[f], size: 16),
              )
            : f == BCChatFilter.invites
            ? Tooltip(
                message: L10n.of(context).chatListInvitesWaitingTooltip,
                child: Icon(icons[f], size: 16),
              )
            : Icon(icons[f], size: 16),
        selected: selected,
        onSelected: (_) => setState(() {
          _filter = f;
          unawaited(_app.setRoomListFilter(f.name));
        }),
        visualDensity: VisualDensity.standard,
        materialTapTargetSize: MaterialTapTargetSize.padded,
      ),
      );
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        // BCChatFilter.all has no Tooltip: its own chip label already reads
        // "All (N total)", and a 'Show all chats' tooltip only restated that
        // in different words — a second, synonymous accessible name for the
        // same chip (device accessibility-tree pass on the Android test device). Every
        // other filter's tooltip carries information the label doesn't.
        child: f == BCChatFilter.all
            ? chip
            : Tooltip(
                message: chipTooltips[f] ?? l10n.chatListChipTipGeneric(filterLabel(f)),
                child: chip,
              ),
      );
    }).toList();
    // UX242 (1): the filter row is ONE line at every window size and is never
    // a scroll viewport (REQ-THEME-037: a viewport clips whichever chip
    // straddles its edge, leaving it unaddressable). All and Unread stay as
    // chips; every other filter, each folder and "Clear" live in a "More
    // filters" popup menu, which is keyboard- and screen-reader-reachable
    // and has 48dp+ items. A dot on the button shows a hidden filter or
    // folder is active.
    const primary = {BCChatFilter.all, BCChatFilter.unread};
    final folders = _coreState.folders;
    final hiddenActive =
        !primary.contains(_filter) || _folderFilter != null;
    final anyActive = _filter != BCChatFilter.all ||
        _hideEmpty ||
        _manualOrder ||
        _folderFilter != null ||
        _searchQuery.isNotEmpty;
    void clearAll() => setState(() {
      _filter = BCChatFilter.all;
      _hideEmpty = false;
      _manualOrder = false;
      _folderFilter = null;
      _searchQuery = '';
      _searchCtrl.clear();
      unawaited(_app.setRoomListFilter(BCChatFilter.all.name));
      unawaited(_app.setManualOrder(false));
    });
    final more = withSemanticsIdAndTooltip(ChatlistIds.moreFilters, l10n.chatListMoreFiltersTooltip, PopupMenuButton<Object>(
      key: ChatlistKeys.moreFilters,
      tooltip: l10n.chatListMoreFiltersTooltip,
      // The label sits on the icon the button already draws, so the button
      // keeps its own tap action and gains a real name (same pattern as the
      // room-options menu below); the tooltip stays for sighted hover.
      icon: Semantics(
        label: l10n.chatListMoreFiltersTooltip,
        child: Badge(
          isLabelVisible: hiddenActive,
          smallSize: 8,
          child: const Icon(Icons.filter_list),
        ),
      ),
      onSelected: (v) {
        if (v is BCChatFilter) {
          setState(() {
            _filter = v;
            unawaited(_app.setRoomListFilter(v.name));
          });
        } else if (v is String) {
          setState(() => _folderFilter = _folderFilter == v ? null : v);
        } else {
          clearAll();
        }
      },
      itemBuilder: (_) => [
        for (final f in BCChatFilter.values.where((x) => !primary.contains(x)))
          CheckedPopupMenuItem<Object>(
            value: f,
            checked: _filter == f,
            height: 48,
            child: Tooltip(
              message: chipTooltips[f] ?? l10n.chatListChipTipGeneric(filterLabel(f)),
              child: Text(texts[f] ?? filterLabel(f)),
            ),
          ),
        for (final folder in folders)
          CheckedPopupMenuItem<Object>(
            value: folder,
            checked: _folderFilter == folder,
            height: 48,
            child: Tooltip(
              message: l10n.chatListChipTipFolder(folder),
              child: Text(folder),
            ),
          ),
        if (anyActive)
          PopupMenuItem<Object>(
            value: const _ClearFilters(),
            height: 48,
            child: Text(l10n.clear),
          ),
      ],
    ));
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      // The filter row must stay on one line (UX242 (1)): a Row whose chips
      // are Flexible, so a long translation shrinks the chip label (it is a
      // scale-down FittedBox) rather than pushing the More button onto a
      // second line at phone width.
      child: Row(
        children: [
          for (final f in BCChatFilter.values.where(primary.contains))
            Flexible(child: chips[BCChatFilter.values.indexOf(f)]),
          SizedBox(width: 48, height: 48, child: more),
        ],
      ),
    );
  }

  void onChatTap(BCRoom room) {
    if (room.isSpace && _filter != BCChatFilter.all) {
      // In spaces view: tapping a space browses its contents
      context.push('/bc/spaces/${room.id}');
      return;
    }
    PerfTrace.event('room_open');
    PerfTrace.watchStall('room_open')(const Duration(seconds: 2));
    // Three-column shell: the chat opens in the pane beside the list.
    final pane = widget.shell ?? _hostShell;
    if (pane != null && pane.paneActive) {
      pane.openRoom(room.id);
      return;
    }
    context.go(roomLocation(room.id));
  }

  Future<void> _logout() async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.logout,
      message: l10n.areYouSureYouWantToLogout,
      confirmLabel: l10n.logout,
      destructive: true,
    );
    if (!confirm) return;
    await _signOut('user');
  }

  /// Leaves the account and shows the sign-in screen, saying so when the
  /// server could not be told.
  Future<void> _signOut(String cause) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final ended = await signOutWithProgress(context, cause);
    if (!ended) {
      messenger?.showSnackBar(
        SnackBar(content: Text(l10n.logoutServerNotReached)),
      );
    }
    if (!mounted) return;
    context.go('/bc/login');
  }

  Future<void> _logoutOtherDevices() async {
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: l10n.logout,
      message: l10n.areYouSureYouWantToLogout,
      confirmLabel: l10n.logout,
      destructive: true,
    );
    if (!confirm) return;
    await _signOut('other-devices');
  }

  /// Renders the filtered rooms with a "New activity" divider inserted before
  /// the first room with unread content that follows a read room.
  ///
  // START_CHAT_LIST_OWN_ROWS
  /// The rows that are not rooms: the on-device agent (without a key it
  /// prompts to add one) and the hub. They are there whether or not the
  /// account has any room, so every body of the list puts them on top. Only
  /// in the plain list: any search text or a filter other than "all" hides
  /// them, so they neither push the matching rooms down nor take clicks meant
  /// for them.
  List<Widget> _ownRows() =>
      _filter == BCChatFilter.all && _searchQuery.isEmpty
          ? const [AgentListEntry(), HubListRow()]
          : const [];

  /// The own rows above a body that has no rooms to show yet: the first sync
  /// still running, or a sync that failed.
  Widget _belowOwnRows(Widget body) {
    final own = _ownRows();
    if (own.isEmpty) return body;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: CustomScrollView(
          slivers: [
            SliverList.list(children: own),
            SliverFillRemaining(hasScrollBody: false, child: body),
          ],
        ),
      ),
    );
  }
  // END_CHAT_LIST_OWN_ROWS

  /// REQ-THEME-006: in the unfiltered/"all" list (no search, no manual
  /// drag order), favourite rooms are already sorted to the front by
  /// `_filteredRooms`'s own comparator (the `all` + empty-search branch
  /// above), so they form one contiguous leading run here. This wraps that
  /// run with a collapsible "Favourites" header — collapsing it hides just
  /// those rooms while the rest of the list keeps rendering normally below.
  List<Widget> _chatListItems() {
    final items = <Widget>[..._ownRows()];
    // Over every known room, not the filtered ones, so a tag does not come
    // and go as the search text or the filter changes.
    final disambiguators = roomDisambiguators(rooms);
    var previousWasRead = true;
    final shared = _sharedByRows();
    // A room that left the account takes its kept row with it.
    final present = {for (final r in rooms) r.id};
    _rows.removeWhere((id, _) => !present.contains(id));
    _rowRooms.removeWhere((id, _) => !present.contains(id));
    final core = _coreState;
    final byId = {for (final r in rooms) r.id: r};
    final favIds = {for (final v in core.favourites) v.id};
    var favouritesHeaderShown = false;
    final sections = [...core.invites, ...core.favourites, ...core.active];
    for (final v in sections) {
      final room = byId[v.id];
      if (room == null) continue;
      final isFavouriteRun = favIds.contains(v.id);
      if (isFavouriteRun && !favouritesHeaderShown) {
        favouritesHeaderShown = true;
        items.add(
          withSemanticsId(ChatlistIds.favouritesSectionHeader, _FavouritesSectionHeader(
            key: ChatlistKeys.favouritesSectionHeader,
            count: core.favourites.length,
            collapsed: _app.favouritesSectionCollapsed,
            onToggle: () => _app.setFavouritesSectionCollapsed(
              !_app.favouritesSectionCollapsed,
            ),
          )),
        );
      }
      final unread = _isUnread(room);
      if (isFavouriteRun && _app.favouritesSectionCollapsed) {
        // Hidden while the section is collapsed, but still tracked for the
        // "New activity" divider below.
        previousWasRead = !unread;
        continue;
      }
      if (unread && previousWasRead) {
        items.add(const _NewActivityDivider());
      }
      items.add(_roomRow(room, disambiguators, shared));
      previousWasRead = !unread;
    }
    final inactive = [
      for (final v in core.inactive)
        if (byId[v.id] != null) byId[v.id]!,
    ];
    if (inactive.isNotEmpty) {
      items.add(
        withSemanticsId(
          ChatlistIds.inactiveSectionHeader,
          _InactiveSectionHeader(
            key: ChatlistKeys.inactiveSectionHeader,
            count: inactive.length,
            expanded: _inactiveExpanded,
            onToggle: () => _setInactiveExpanded(!_inactiveExpanded),
          ),
        ),
      );
      if (_inactiveExpanded) {
        for (final room in inactive) {
          items.add(_roomRow(room, disambiguators, shared));
        }
      }
    }
    return items;
  }

  // START_CHAT_LIST_ROW_CACHE
  /// The rows as last built, each under a hash of everything it shows. The
  /// same instance handed back is a row the framework does not build again:
  /// opening a room builds the row that lost the selection and the one that
  /// got it, not every row on screen. A changed setting drops them all
  /// ([_onAppState]); theme and language reach a kept row through its own
  /// inherited lookups.
  final Map<String, (int, Widget)> _rows = {};

  /// The room behind each row as of the last build: a kept row answers its
  /// taps with it.
  final Map<String, BCRoom> _rowRooms = {};

  /// What every row shows alike, read once for a build of the list: the
  /// signed-in user (a call into the core), the language, the day.
  int _sharedByRows() {
    final now = DateTime.now();
    return Object.hash(
      _backend.userId,
      L10n.of(context).chatListOpenChatTooltip,
      // A time of today is written as hours, an older one as a date.
      now.year * 10000 + now.month * 100 + now.day,
    );
  }

  Widget _roomRow(
    BCRoom room,
    Map<String, String> disambiguators,
    int shared,
  ) {
    final unread = _isUnread(room);
    final shows = Object.hash(
      _roomSignature(room),
      room.latestRepeat,
      room.latestEvent?.caption,
      HiddenMessages.isHidden(room.id, room.latestEvent?.id),
      unread,
      _app.unreadRooms.contains(room.id),
      _searchQuery,
      room.isSpace ? _notificationCountFor(room) : null,
      _app.folderOf(room.id),
      room.id == _highlightedSearchRoomId,
      _dmPresence[room.id],
      disambiguators[room.id],
      room.id == openPaneRoomId,
      shared,
    );
    _rowRooms[room.id] = room;
    final kept = _rows[room.id];
    if (kept != null && kept.$1 == shows) return kept.$2;
    final row = _buildRoomRow(room.id, unread, disambiguators);
    _rows[room.id] = (shows, row);
    return row;
  }
  // END_CHAT_LIST_ROW_CACHE

  Widget _buildRoomRow(
    String id,
    bool unread,
    Map<String, String> disambiguators,
  ) {
    final room = _rowRooms[id]!;
    final isInvite = room.membership == BCMembership.invite;
    BCRoom current() => _rowRooms[id]!;
    return Tooltip(
      key: ChatlistKeys.roomTooltip(room.id),
      message: L10n.of(context).chatListOpenChatTooltip,
      // The row's own node already carries a real label (the chat name);
      // a tooltip node here would be a tappable (long-press) node named
      // only by its tooltip. The tooltip stays for mouse hover.
      excludeFromSemantics: true,
      child: BCChatListItem(
        key: ValueKey(room.id),
        room: room,
        onTap: () => onChatTap(current()),
        onLongPress: isInvite ? null : () => _showRoomMenu(current()),
        manuallyUnread: _app.unreadRooms.contains(room.id),
        highlight: _searchQuery,
        onAccept: isInvite ? () => _acceptInvite(current()) : null,
        onDecline: isInvite ? () => _declineInvite(current()) : null,
        onInviteInfo: isInvite ? () => _showInviteInfo(current()) : null,
        notificationCountOverride:
            room.isSpace ? _notificationCountFor(room) : null,
        hasUnreadOverride: room.isSpace ? unread : null,
        folder: _app.folderOf(room.id),
        keyboardHighlighted: room.id == _highlightedSearchRoomId,
        presence: _dmPresence[room.id],
        disambiguator: disambiguators[room.id],
        selected: room.id == openPaneRoomId,
      ),
    );
  }

  /// REQ-ROOM-018: the actual room-list content, as slivers for
  /// `BCChatList`'s own `CustomScrollView` (see `build()`'s doc comment on
  /// why the whole page is one `CustomScrollView` now, not just this list).
  ///
  /// Each empty-state box keeps its existing "0.6 of screen height" sizing
  /// (fixed by a prior pass, see the `SizedBox` below) unchanged — it just
  /// lives directly in a `SliverToBoxAdapter` now instead of also being
  /// wrapped in its own separate `ListView`: that inner `ListView` used to
  /// exist only so `RefreshIndicator` always had a `Scrollable` descendant to
  /// listen to regardless of which branch was showing, and so the box itself
  /// could scroll if it didn't fit its `Expanded` area — both jobs are now
  /// done by the outer `CustomScrollView` itself, so the extra per-branch
  /// `ListView` wrapper would just be redundant nesting.
  ///
  /// The populated branches use `SliverList.builder`/`SliverReorderableList`
  /// (not `SliverList(children: [...])`) so rows are still built lazily on
  /// demand — only what's near the viewport — matching `ListView.builder`'s
  /// existing laziness rather than forcing every row's element/render object
  /// into memory at once.
  List<Widget> _roomListSlivers(ThemeData theme, List<Widget> listItems) {
    final l10n = L10n.of(context);
    if (_filteredRooms.isEmpty) {
      final Widget content;
      if (_searchQuery.isNotEmpty) {
        content = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.search_off,
              size: 64,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              l10n.chatListNoRoomsMatch(_searchQuery),
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              L10n.of(context).chatListTryDifferentSearchHint,
              style: TextStyle(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.tonal(
              onPressed: () => setState(() {
                _searchCtrl.clear();
                _searchQuery = _searchCtrl.text;
              }),
              child: Text(L10n.of(context).clearSearch),
            ),
          ],
        );
      } else if (_filter == BCChatFilter.invites) {
        content = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.person_add,
              size: 64,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              L10n.of(context).chatListNoPendingInvites,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        );
      } else if (_filter == BCChatFilter.spaces) {
        content = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_off_outlined,
              size: 64,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              L10n.of(context).chatListNoSpacesYet,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 4),
            Text(
              L10n.of(context).chatListSpacesEmptyHint,
              style: TextStyle(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        );
      } else {
        content = _syncFailed
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.sync_problem, size: 64, color: theme.colorScheme.error),
                  const SizedBox(height: 16),
                  Text(
                    L10n.of(context).chatListSyncFailedTitle,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.tonal(
                    onPressed: _refresh,
                    child: Text(L10n.of(context).chatListSyncFailedTapRetryLabel),
                  ),
                ],
              )
            : Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.chat_bubble_outline,
              size: 64,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              L10n.of(context).chatListNoRoomsYet,
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            // The empty list's primary action was measured at 347.4x6.5: the
            // button's own rect is full height, but the inner scroll viewport
            // clips it to a sliver at the box's bottom edge. Give the control
            // its own named node with a 48dp minimum (the same shape as the
            // refresh/scroll-top fixes) so it is addressable by label and its
            // target is never the clipped sliver.
            Semantics(
              button: true,
              label: L10n.of(context).chatListJoinRoomButton,
              excludeSemantics: true,
              onTap: _joinRoom,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: FilledButton.tonal(
                  onPressed: _joinRoom,
                  child: Text(L10n.of(context).chatListJoinRoomButton),
                ),
              ),
            ),
            const SizedBox(height: 8),
            // Signed tap target: the button's own semantics carry the label, but
            // on Android the merged node can lose it, so expose it explicitly.
            Semantics(
              button: true,
              label: L10n.of(context).chatListStartDirectChatButton,
              excludeSemantics: true,
              onTap: _createDm,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: OutlinedButton(
                  onPressed: _createDm,
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                  child: Text(L10n.of(context).chatListStartDirectChatButton),
                ),
              ),
            ),
          ],
        );
      }
      return [
        SliverList.list(children: _ownRows()),
        SliverToBoxAdapter(
          // REQ-ROOM-018: `* 0.6` can be shorter than this content's
          // intrinsic height on landscape/short-height screens (verified via
          // widget test — a plain phone-landscape size like 640x360
          // overflows this Column by a few pixels even with no rotation/
          // backgrounding involved). SingleChildScrollView keeps the fixed
          // 0.6-height sizing/centering for the common case while letting
          // content scroll instead of overflowing when it doesn't fit — this
          // inner-scroll behavior is unchanged from before this file's
          // CustomScrollView restructure; only the redundant ListView-per-
          // branch wrapper around it was removed.
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.6,
            child: Center(child: SingleChildScrollView(child: content)),
          ),
        ),
      ];
    }
    // The own rows are not part of the order the user drags.
    if (_manualOrder) {
      return [SliverList.list(children: _ownRows()), _reorderableList()];
    }
    // A row that changed place (a divider came or went, a new message moved
    // it) is found by its key and moved, not built anew.
    final places = {
      for (final (index, item) in listItems.indexed)
        ?item.key: index,
    };
    return [
      SliverList.builder(
        itemCount: listItems.length,
        itemBuilder: (context, index) => listItems[index],
        findChildIndexCallback: (key) => places[key],
      ),
    ];
  }

  /// REQ-ROOM-003: drag-to-reorder list. No "new activity" divider here —
  /// manual order is explicitly the user overriding the recency/unread
  /// grouping, so re-inserting it would fight the very thing being toggled.
  ///
  /// REQ-ROOM-018: returns a sliver (`SliverReorderableList`) rather than a
  /// standalone scrollable `ReorderableListView`, so drag-reorder mode can
  /// sit directly inside `BCChatList`'s own `CustomScrollView` slivers list
  /// alongside the header chrome — one shared scroll position for the whole
  /// page instead of nesting a second, independent scrollable inside it
  /// (that kind of nesting, forced by the old fixed-header `Column` +
  /// `Expanded`, is part of why a short/landscape viewport could overflow
  /// before — see this requirement's audit entry). `onReorder` (rather than
  /// the newer `onReorderItem`) is kept deliberately here: both exist on
  /// `SliverReorderableList`, but they hand back a differently-adjusted
  /// `newIndex` (`onReorderItem`'s newIndex already accounts for the removed
  /// item at `oldIndex`; `onReorder`'s does not — see reorderable_list.dart's
  /// own `_handleReorderItem`), and the `newIndex - 1` adjustment below was
  /// written for the latter. Keeping `onReorder` preserves this callback's
  /// index math byte-for-byte from before this sliver restructure instead of
  /// also re-deriving it as an unrelated side effect of an unrelated layout
  /// change. The deprecated `onReorder` it carried has since moved to
  /// `onReorderItem`, which does that index correction itself.
  Widget _reorderableList() {
    final roomsInOrder = _filteredRooms;
    final disambiguators = roomDisambiguators(rooms);
    return SliverReorderableList(
      itemCount: roomsInOrder.length,
      // onReorderItem, not onReorder: the replacement already adjusts newIndex
      // for the item removed at oldIndex, which is precisely the correction the
      // insert below used to make by hand. Keeping both would shift every
      // downward move by one.
      onReorderItem: (oldIndex, newIndex) {
        // Reorder just the currently-visible ids, then append everything
        // else the app knows about that isn't in this filtered view —
        // rooms outside the current filter keep their previous relative
        // order (from the last saved order, or natural order if never
        // manually placed before).
        final ids = roomsInOrder.map((r) => r.id).toList();
        final id = ids.removeAt(oldIndex);
        ids.insert(newIndex, id);
        final placed = ids.toSet();
        final others = _app.customOrder.where((i) => !placed.contains(i));
        final merged = <String>[...ids, ...others];
        final mergedSet = merged.toSet();
        for (final r in rooms) {
          if (!mergedSet.contains(r.id)) merged.add(r.id);
        }
        _app.setCustomOrder(merged);
      },
      itemBuilder: (context, index) {
        final room = roomsInOrder[index];
        final isInvite = room.membership == BCMembership.invite;
        return ListTile(
          key: ValueKey(room.id),
          contentPadding: EdgeInsets.zero,
          title: BCChatListItem(
            room: room,
            onTap: () => onChatTap(room),
            highlight: _searchQuery,
            onAccept: isInvite ? () => _acceptInvite(room) : null,
            onDecline: isInvite ? () => _declineInvite(room) : null,
            onInviteInfo: isInvite ? () => _showInviteInfo(room) : null,
            notificationCountOverride: room.isSpace
                ? _notificationCountFor(room)
                : null,
            hasUnreadOverride: room.isSpace ? _isUnread(room) : null,
            folder: _app.folderOf(room.id),
            keyboardHighlighted: room.id == _highlightedSearchRoomId,
            presence: _dmPresence[room.id],
            disambiguator: disambiguators[room.id],
          ),
          trailing: ReorderableDragStartListener(
            index: index,
            child: const Padding(
              padding: EdgeInsets.only(right: 8),
              child: Icon(Icons.drag_handle),
            ),
          ),
        );
      },
    );
  }

  /// The left inset that puts a full-window-width control on the same line as
  /// the centred list column: zero at or below the column width, half the
  /// leftover width above it. One definition, so the header and the column
  /// cannot each grow their own idea of where the left line is.
  static double _listColumnLeftInset(double width) {
    const column = 1200.0;
    return width > column ? (width - column) / 2 : 0;
  }

  /// The shell this list hosts itself on the `/bc/rooms` page (tabs on a
  /// phone, rail + list + pane when wide). Null when used any other way: in a
  /// test, as another shell's list column, or on another route.
  ShellController? _hostShell;

  @override
  Widget build(BuildContext context) {
    _refreshCoreIfInputsChanged();
    final router = GoRouter.maybeOf(context);
    final hosts =
        widget.shell == null &&
        widget.rooms == null &&
        router != null &&
        router.routeInformationProvider.value.uri.path == '/bc/rooms';
    if (!hosts) return _listFollowingPane(context);
    final shell = _hostShell ??= ShellController();
    return ShellFrame(
      controller: shell,
      onNewChat: _showNewChatMenu,
      chats: _listFollowingPane(context),
      directory: const BCRoomDirectory(),
      settings: const BCSettingsShell(section: '', child: BCUserSettings()),
    );
  }

  /// The room open in the right pane while the three-column layout shows it;
  /// null in the phone layout and when no pane is hosted.
  String? get openPaneRoomId {
    final pane = widget.shell ?? _hostShell;
    return pane != null && pane.paneActive ? pane.roomId.value : null;
  }

  /// The list, rebuilt when the pane opens another room so the open room's
  /// row follows it.
  Widget _listFollowingPane(BuildContext context) {
    final pane = widget.shell ?? _hostShell;
    if (pane == null) return _buildList(context);
    return ValueListenableBuilder<String?>(
      valueListenable: pane.roomId,
      builder: (context, _, _) => _buildList(context),
    );
  }

  /// Opens the same menu as the list's own "more" button, anchored to the
  /// rail's new-chat button (the widest-window entry point to it).
  void _showNewChatMenu() {
    PopupMenuButtonState<String>? menu;
    void visit(Element e) {
      if (menu != null) return;
      if (e is StatefulElement && e.state is PopupMenuButtonState<String>) {
        menu = e.state as PopupMenuButtonState<String>;
        return;
      }
      e.visitChildren(visit);
    }

    _moreMenuAnchor.currentContext?.visitChildElements(visit);
    menu?.showButtonMenu();
  }

  final GlobalKey _moreMenuAnchor = GlobalKey();

  Widget _buildList(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final listItems = _chatListItems();

    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event.logicalKey == LogicalKeyboardKey.enter &&
            event is KeyDownEvent &&
            _searchQuery.trim().isNotEmpty &&
            _filteredRooms.isNotEmpty) {
          onChatTap(_filteredRooms.first);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.escape &&
            event is KeyDownEvent) {
          if (_searchQuery.isNotEmpty) {
            _searchCtrl.clear();
            _searchQuery = '';
            setState(() {});
            return KeyEventResult.handled;
          }
          // REQ-CHAT-068: Escape must not trigger logout as a side effect. Logout is
          // an explicit user action (chat list menu / settings), so an
          // ambient Escape — including any key event that arrives while the
          // outer Focus node is auto-focused at startup — must not open the
          // confirmation dialog on top of the room list.
          return KeyEventResult.ignored;
        }
        if (HardwareKeyboard.instance.isControlPressed) {
          switch (event.logicalKey) {
            case LogicalKeyboardKey.keyF:
              _searchFocusNode.requestFocus();
              setState(() {});
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyK:
              _joinRoom();
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyN:
              if (HardwareKeyboard.instance.isShiftPressed) {
                if (mounted) _createRoom();
              } else {
                if (mounted) _createDm();
              }
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyS:
              if (HardwareKeyboard.instance.isShiftPressed) {
                if (mounted) context.push('/bc/settings');
                return KeyEventResult.handled;
              }
            default:
          }
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        // the list column of the design; the pane beside it is white
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerLowest,
        appBar: AppBar(
          // The header, the search field and the rows must read as ONE column.
          // The rows sit in a centred maxWidth:800 column while an AppBar
          // title is pinned to the window's own left edge, so on a wider
          // window the header floated above empty space as wide as that
          // inset. Same offset here puts it on the list's left line, and on a
          // narrow window the offset is zero and nothing moves.
          // The titleSpacing of 12 on wide windows matches the body
          // content's 12px left padding inside the centred
          // ConstrainedBox — the search bar, the hint lines and the
          // filter chips all start there — so the title text joins that
          // same left line instead of sitting 4px right of it at the
          // AppBar's default 16; on a narrow window the spacing stays
          // at that default (null) so nothing moves there.
          titleSpacing: MediaQuery.sizeOf(context).width > 800 ? 12.0 : null,
          title: Padding(
            padding: EdgeInsets.only(
              left: _listColumnLeftInset(MediaQuery.sizeOf(context).width),
            ),
            child: Semantics(
              header: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // REQ-ROOM-018: a bare, unbounded `Text` here — the room count can
                  // grow arbitrarily long ("... total · ... unread") — is a real
                  // RenderFlex-overflow risk once the trailing action icons (switch
                  // account, mark-all-read, invites, room-options menu) leave only a
                  // narrow title slot, e.g. on a rotated narrow-landscape phone.
                  // Found the same way as the two footer-row fixes below: this is
                  // the first time any test has ever actually built this REAL
                  // AppBar (the live-backend login gate always blocked it before —
                  // see chat_list_di_seam_test.dart). `Flexible` + ellipsis lets the
                  // title shrink/truncate instead of overflowing regardless of
                  // exactly how long the count text or how narrow the title slot
                  // ends up being.
                  Flexible(
                    child: Tooltip(
                      message: l10n.chatListYourConversationsTooltip,
                      child: Text(
                        _filter == BCChatFilter.all
                            ? l10n.chatListChatsTotal(l10n.chats, rooms.length)
                            : '${l10n.chatListChatsTotal(l10n.chats, rooms.length)} · ${_filterDisplayName(l10n, _filter)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  // `widget.rooms == null` (the DI seam's default/production path,
                  // see BCChatList's own doc comment): a test-injected room list has
                  // no real backend sync loop running behind it at all (initState
                  // deliberately never calls `_refresh()` for one — see the matching
                  // comment there), so an indeterminate "still syncing" spinner
                  // would be actively misleading there, not just decorative. It
                  // also happens to be exactly the kind of perpetually-animating
                  // widget `WidgetTester.pumpAndSettle()` can never observe going
                  // quiet — suppressing it for the seam's own path is what lets a
                  // widget test using this seam reach a stable, assertable frame at
                  // all, on top of being the more accurate thing to show.
                  // The indicator is for a sync IN FLIGHT, and nothing else.
                  //
                  // It used to be gated on `widget.rooms == null && !_initialLoading
                  // && _syncError == null`, which in the production path is simply
                  // "always". Measured on a real desktop run: this spinner turned
                  // for more than three minutes on a screen whose own footer read
                  // "Synced just now" -- an indeterminate "still syncing" claim
                  // about a sync that had already finished, and a permanently
                  // animating widget that no screenshot could ever catch at rest.
                  //
                  // It is bound now to `_syncing`, which this screen raises around
                  // a refresh it started itself and lowers when that refresh
                  // returns. A test-injected room list never starts one, so the DI
                  // seam still sees no spinner -- the same outcome as before, now
                  // true by construction rather than by a special case.
                  if (_syncing && _syncError == null) ...[
                    const SizedBox(width: 8),
                    Tooltip(
                      message: l10n.chatListSyncingTooltip,
                      child: SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (widget.rooms == null && _startupSource != null) ...[
                      const SizedBox(width: 6),
                      BCStartupProgressLabel(source: _startupSource!),
                    ],
                  ],
                  if (_syncError != null) ...[
                    const SizedBox(width: 8),
                    Tooltip(
                      message: _syncError,
                      child: Icon(
                        Icons.cloud_off,
                        size: 16,
                        color: BCPalette.of(context).amberHi,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (_hasUnreadRooms) ...[
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                child: Semantics(
                  button: true,
                  label: l10n.chatListMarkAllReadTooltip,
                  tooltip: l10n.chatListMarkAllReadTooltip,
                  excludeSemantics: true,
                  onTap: _markAllReadButton == null
                      ? null
                      : () => unawaited(_markAllReadButton!()),
                  child: IconButton(
                    icon: Badge(
                      label: Text('$_totalUnread'),
                      isLabelVisible: _totalUnread > 0,
                      child: const Icon(Icons.done_all),
                    ),
                    tooltip: l10n.chatListMarkAllReadTooltip,
                    onPressed: _markAllReadButton,
                  ),
                ),
              ),
            ],
            // REQ-THEME-037: this control was announced only through its
            // tooltip, which is what the snapshot checker calls NAMED ONLY BY
            // TOOLTIP -- reachable for a screen reader, unreachable by
            // anything that searches by label.
            //
            // The name goes on this control's OWN node, and
            // `excludeSemantics: true` is what makes that literal: the
            // IconButton's node and its tooltip are dropped, and this wrapper
            // is the only node -- named, and carrying the tap action itself,
            // so naming it costs it nothing. `MergeSemantics` was tried here
            // first and measurably does NOT work on this widget: the
            // IconButton's node is a boundary, so the merge leaves two nodes
            // and the label lands on the one with no action.
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
              child: withHoverTooltip(l10n.userSettingsAddOrSwitchAccounts, Semantics(
                identifier: AccountSwitchIds.accountSwitchOpen,
                button: true,
                label: l10n.userSettingsAddOrSwitchAccounts,
                tooltip: l10n.userSettingsAddOrSwitchAccounts,
                excludeSemantics: true,
                onTap: () => unawaited(_switchAccount()),
                child: IconButton(
                  key: AccountSwitchKeys.accountSwitchOpen,
                  icon: const Icon(Icons.swap_horiz),
                  tooltip: l10n.userSettingsAddOrSwitchAccounts,
                  onPressed: _switchAccount,
                ),
              )),
            ),
            if (_inviteCount > 0)
              IconButton(
                icon: Badge(
                  label: Text('$_inviteCount'),
                  child: const Icon(Icons.person_add_alt_1),
                ),
                tooltip: l10n.chatListInvitesTooltip,
                onPressed: () => setState(() {
                  _filter = BCChatFilter.invites;
                }),
              ),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
              child: KeyedSubtree(
                key: _moreMenuAnchor,
                child: withSemanticsIdAndTooltip(
                ChatlistIds.popupRoomOptions,
                l10n.more,
                PopupMenuButton<String>(
                key: ChatlistKeys.popupRoomOptions,
              tooltip: l10n.more,
              // REQ-THEME-037: the label goes INSIDE the button, on the icon it
              // already draws. Wrapping the whole PopupMenuButton instead gives the
              // node a name while leaving it without a tap action — named but inert,
              // which is worse than unnamed. Here the button keeps its own action and
              // gains the name; the tooltip above stays for sighted hover.
              icon: Semantics(
                label: l10n.more,
                child: const Icon(Icons.more_vert),
              ),
              onSelected: (value) {
                switch (value) {
                  case 'join':
                    _joinRoom();
                  case 'dm':
                    _createDm();
                  case 'group':
                    _createRoom();
                  case 'space':
                    _createSpace();
                  case 'hideempty':
                    setState(() => _hideEmpty = !_hideEmpty);
                  case 'manualorder':
                    setState(() {
                      _manualOrder = !_manualOrder;
                      unawaited(_app.setManualOrder(_manualOrder));
                    });
                  case 'markall':
                    _markAllRead();
                  case 'directory':
                    context.push('/bc/directory');
                  case 'settings':
                    context.push('/bc/settings');
                  case 'syncnow':
                    _refresh();
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatListSyncingEllipsis)),
                    );
                  case 'shortcuts':
                    _showShortcuts();
                  case 'logout-devices':
                    _logoutOtherDevices();
                  case 'logout':
                    _logout();
                }
              },
              itemBuilder: (ctx) => [
                PopupMenuItem(
                  key: ChatlistKeys.menuJoinRoom,
                  value: 'join',
                  child: withSemanticsId(ChatlistIds.menuJoinRoom, ListTile(
                    leading: const Icon(Icons.add),
                    title: Text(l10n.chatListJoinRoomMenuItem),
                  )),
                ),
                PopupMenuItem(
                  key: ChatlistKeys.menuNewDm,
                  value: 'dm',
                  child: withSemanticsId(ChatlistIds.menuNewDm, ListTile(
                    leading: const Icon(Icons.person_add),
                    title: Text(l10n.chatListNewDmMenuItem),
                  )),
                ),
                PopupMenuItem(
                  key: ChatlistKeys.menuNewGroup,
                  value: 'group',
                  child: withSemanticsId(ChatlistIds.menuNewGroup, ListTile(
                    leading: const Icon(Icons.group_add),
                    title: Text(l10n.chatListNewGroupMenuItem),
                  )),
                ),
                PopupMenuItem(
                  key: ChatlistKeys.menuNewSpace,
                  value: 'space',
                  child: withSemanticsId(ChatlistIds.menuNewSpace, ListTile(
                    leading: const Icon(Icons.workspaces_outline),
                    title: Text(l10n.chatListNewSpaceMenuItem),
                  )),
                ),
                const PopupMenuDivider(),
                CheckedPopupMenuItem<String>(
                  key: ChatlistKeys.menuHideEmpty,
                  value: 'hideempty',
                  checked: _hideEmpty,
                  child: withSemanticsId(ChatlistIds.menuHideEmpty, Text(l10n.chatListHideEmptyLabel)),
                ),
                // REQ-ROOM-003: toggle drag-to-reorder mode. The saved order
                // itself always persists — this only switches the active sort.
                CheckedPopupMenuItem<String>(
                  key: ChatlistKeys.menuManualOrder,
                  value: 'manualorder',
                  checked: _manualOrder,
                  child: withSemanticsId(ChatlistIds.menuManualOrder, Text(l10n.chatListManualOrderLabel)),
                ),
                const PopupMenuDivider(),
                // FC #541: mark all as read.
                PopupMenuItem(
                  value: 'markall',
                  child: ListTile(
                    leading: const Icon(Icons.done_all),
                    title: Text(l10n.chatViewMarkAllReadTooltip),
                  ),
                ),
                if (_app.boolOf(SettingKeys.publicGroups)) ...[
                  const PopupMenuDivider(),
                  // FC #243: public group browsing (room directory) is toggleable.
                  PopupMenuItem(
                    value: 'directory',
                    child: ListTile(
                      leading: const Icon(Icons.explore),
                      title: Text(l10n.chatListBrowseRoomsMenuItem),
                    ),
                  ),
                ],
                PopupMenuItem(
                  value: 'syncnow',
                  child: ListTile(
                    leading: const Icon(Icons.sync),
                    title: Text(l10n.chatListSyncNowMenuItem),
                  ),
                ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: 'settings',
                  child: ListTile(
                    leading: const Icon(Icons.settings),
                    title: Text(l10n.settings),
                  ),
                ),
                PopupMenuItem(
                  value: 'shortcuts',
                  child: ListTile(
                    leading: const Icon(Icons.keyboard),
                    title: Text(l10n.chatViewShortcutsTitle),
                  ),
                ),
                PopupMenuItem(
                  key: ChatlistKeys.menuLogoutDevices,
                  value: 'logout-devices',
                  child: withSemanticsId(ChatlistIds.menuLogoutDevices, ListTile(
                    leading: const Icon(Icons.devices),
                    title: Text(l10n.logout),
                  )),
                ),
                PopupMenuItem(
                  key: ChatlistKeys.menuLogout,
                  value: 'logout',
                  child: withSemanticsId(ChatlistIds.menuLogout, ListTile(
                    leading: const Icon(Icons.logout),
                    title: Text(l10n.logout),
                  )),
                ),
              ],
            ),
            ),
            ),
            ),
          ],
        ),
        // REQ-PLAT-030: Scaffold does not automatically inset its `body`
        // from left/right/bottom system padding — only the AppBar's own
        // content is auto-inset (top is already excluded here since an
        // AppBar is present, hence `top: false`; see Scaffold's own
        // MediaQueryData.padding doc comment: "The scaffold's body is not
        // inset by this padding value... The SafeArea widget can be used
        // within the scaffold's body to effect this padding"). Without
        // this, a display cutout or a 3-button nav bar relocated to a
        // side edge in landscape (#2375) could sit flush against, or clip,
        // room-list content.
        body: SafeArea(
          top: false,
          child: _syncError != null
              ? _belowOwnRows(Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.cloud_off,
                        size: 48,
                        color: theme.colorScheme.error,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        l10n.chatListSyncFailedTitle,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _syncError!,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.tonal(
                        onPressed: _refresh,
                        child: Text(l10n.retry),
                      ),
                    ],
                  ),
                ))
              : _initialLoading
              ? _belowOwnRows(const Center(child: CircularProgressIndicator()))
              // REQ-PLAT-039: cap the room list's own width and center it on a
              // wide/unfolded screen, mirroring chat_view.dart's identical
              // `Center(child: ConstrainedBox(constraints: BoxConstraints(
              // maxWidth: 800)))` treatment of the message timeline — without
              // this, the list was the one screen left stretching its rows
              // full-width with a large unused trailing gap on a wide display,
              // inconsistent with the rest of the app. This does not add the
              // side-by-side master-detail split the requirement's "list and
              // chat panel side by side" verify clause also asks for (that
              // needs a StatefulShellRoute-based routing refactor, deliberately
              // not attempted here — see the audit gap) — it only fixes the
              // width-stretch inconsistency this list specifically had.
              // REQ-ROOM-018: the header chrome above (hint text, search bar,
              // StoriesBar, filter chips, room-count summary) used to be fixed,
              // non-scrolling `Column` siblings of an `Expanded` room-list area —
              // on a genuinely short landscape height (roughly <410px of total
              // window height, e.g. a plain 800x400 rotation) that header chrome
              // alone was already taller than the available space, so the outer
              // `Column` overflowed regardless of whether the room list was
              // empty or populated (confirmed directly at 800x400/640x360; see
              // this requirement's own audit entry for the full account). A
              // `CustomScrollView` makes the WHOLE page — header chrome and room
              // list together — one scrollable region instead of a fixed-header-
              // then-bounded-list split, so a short viewport scrolls instead of
              // overflowing. `scrollController` is the same controller the FAB's
              // "scroll to top" button and `_showScrollTop`'s offset listener
              // already use below — both keep working unchanged, since
              // CustomScrollView accepts the same ScrollController a ListView
              // did. RefreshIndicator now wraps the whole scroll view (it used
              // to wrap only the inner room-list/empty-state area) — pull-to-
              // refresh still works the same way from the user's perspective
              // (Material's RefreshIndicator listens for scroll notifications
              // bubbling up from any descendant Scrollable, so wrapping
              // CustomScrollView directly is the documented pattern, not a
              // special case — see refresh_indicator.dart), it's just reachable
              // from anywhere on the page now instead of only over the list.
              // `AlwaysScrollableScrollPhysics` keeps that reachable even when
              // the page's total content happens to be shorter than the
              // viewport (a short room list with little header content) and
              // there'd otherwise be nothing to overscroll — see refresh_
              // indicator.dart's own "Troubleshooting" doc section for exactly
              // this caveat.
              : RefreshIndicator(
                  onRefresh: _refresh,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1200),
                      child: CustomScrollView(
                        controller: scrollController,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverToBoxAdapter(child: _searchBar()),
                          if (_searchQuery.isEmpty)
                            SliverToBoxAdapter(child: _filterChips()),
                          if (_searchQuery.isEmpty)
                            SliverToBoxAdapter(child: _roomCountSummary()),
                          if (_filter == BCChatFilter.spaces)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(12, 2, 4, 0),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        l10n.chatListSpacesGroupHint,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                    // REQ-ROOM-022: collapse/expand the spaces section —
                                    // works even when the list is empty, and reopens in
                                    // the same (expanded/collapsed) state it was left in.
                                    Tooltip(
                                      message: _app.spacesSectionCollapsed
                                          ? L10n.of(context).chatListExpandSpacesTooltip
                                          : L10n.of(context).chatListCollapseSpacesTooltip,
                                      child: IconButton(
                                        icon: Icon(
                                          _app.spacesSectionCollapsed
                                              ? Icons.expand_more
                                              : Icons.expand_less,
                                          size: 20,
                                        ),
                                        visualDensity: VisualDensity.standard,
                                        style: IconButton.styleFrom(
                                          tapTargetSize: MaterialTapTargetSize.padded,
                                        ),
                                        onPressed: () =>
                                            _app.setSpacesSectionCollapsed(
                                              !_app.spacesSectionCollapsed,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (_filter == BCChatFilter.mentions)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  2,
                                  12,
                                  0,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    l10n.chatListMentionsHighlightedHint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (_filter == BCChatFilter.muted)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  2,
                                  12,
                                  0,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    l10n.chatListMutedNoNotifyHint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (_inviteCount > 0 &&
                              _filter != BCChatFilter.invites)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  2,
                                  12,
                                  0,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    l10n.chatListInvitesAttentionHint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (_searchQuery.isNotEmpty)
                            SliverToBoxAdapter(child: _searchSummary()),
                          if (_filter == BCChatFilter.spaces &&
                              _app.spacesSectionCollapsed)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  24,
                                  12,
                                  24,
                                ),
                                child: Center(
                                  child: Text(
                                    l10n.chatListSpacesCollapsedHint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else
                            ..._roomListSlivers(theme, listItems),
                          // REQ-E2EE-020: this used to be followed by a second,
                          // unconditional footer row claiming "Chats are
                          // encrypted end-to-end" under every room list, with no
                          // `if` gating it on any room's `isEncrypted` at all —
                          // so it rendered identically whether the list held
                          // zero, some, or every room encrypted (and a list
                          // can legitimately hold unencrypted rooms, whatever
                          // `encryptNewRoomsByDefault` is set to). Removed
                          // rather than gated: gating it on "every currently
                          // shown room is encrypted" would just relocate the
                          // same class of bug (a value that must be kept fresh
                          // as rooms are added/removed/filtered/re-encrypted, the
                          // same "cached instead of read live" shape this
                          // requirement's other half — ChatController.isEncrypted
                          // — was fixed for), for a claim that per-room state
                          // already carries: each row's own lock icon
                          // (chat_list_item.dart, `if (room.isEncrypted)`) and
                          // each message's own encryption indicator (REQ-E2EE-004)
                          // already tell the truth about that specific room,
                          // making a list-wide banner redundant even when true.
                          //
                          // The panel that stood here said "Synced rooms
                          // update live" — a permanent, always-true claim
                          // about a capability, in the same muted footer voice
                          // as the real status line right below it. Two texts
                          // about syncing, side by side, and the one that
                          // carried no information was the one that never
                          // went away. The ⟳ moved into [_syncFooter], so the
                          // row the user reads now is the row that says when
                          // the last sync actually happened.
                          if (_lastSync != null || _syncFailed)
                            SliverToBoxAdapter(
                              child: Semantics(
                                identifier: ChatlistIds.syncStatus,
                                child: _syncFooter(theme),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
        floatingActionButton: _showScrollTop
            ? ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                child: Semantics(
                button: true,
                label: l10n.chatListScrollToTopTooltip,
                tooltip: l10n.chatListScrollToTopTooltip,
                container: true,
                excludeSemantics: true,
                onTap: () => scrollController.animateTo(
                  0,
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOut,
                ),
                child: FloatingActionButton.small(
                  tooltip: l10n.chatListScrollToTopTooltip,
                  onPressed: () => scrollController.animateTo(
                    0,
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.easeOut,
                  ),
                  child: const Icon(Icons.keyboard_arrow_up),
                ),
              ),
              )
            : null,
      ),
    );
  }
}

class _NewActivityDivider extends StatelessWidget {
  const _NewActivityDivider();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          const Expanded(child: Divider(height: 1)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Tooltip(
              message: l10n.chatListUnreadMessagesTooltip,
              child: Text(
                l10n.chatListNewActivityLabel,
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const Expanded(child: Divider(height: 1)),
        ],
      ),
    );
  }
}

/// Prefs key for the expanded state of the "Inactive (N)" section.
const _inactiveExpandedPref = 'inactive_section_expanded';

class _InactiveSectionHeader extends StatelessWidget {
  const _InactiveSectionHeader({
    super.key,
    required this.count,
    required this.expanded,
    required this.onToggle,
  });

  final int count;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Material(
      color: BCPalette.of(context).transparent,
      child: InkWell(
        onTap: onToggle,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
          child: Row(
            children: [
              Icon(Icons.history, size: 14, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.chatListInactiveSection(count),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
              ),
              Icon(
                expanded ? Icons.expand_less : Icons.expand_more,
                size: 20,
                color: color,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// REQ-THEME-006: collapsible "Favourites" section header shown above the
/// favourite rooms in the unfiltered/"all" room list — same collapse/expand
/// affordance as the spaces filter's header (chat_list.dart's
/// `spacesSectionCollapsed` Tooltip/IconButton above), backed by its own
/// persisted [AppState.favouritesSectionCollapsed] flag.
class _FavouritesSectionHeader extends StatelessWidget {
  const _FavouritesSectionHeader({
    super.key,
    required this.count,
    required this.collapsed,
    required this.onToggle,
  });

  final int count;
  final bool collapsed;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: BCPalette.of(context).transparent,
      child: InkWell(
        onTap: onToggle,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 4, 2),
          child: Row(
            children: [
              Icon(
                Icons.favorite,
                size: 14,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  L10n.of(context).chatListFavouritesHeader(count),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Tooltip(
                message: collapsed
                    ? L10n.of(context).chatListExpandFavouritesTooltip
                    : L10n.of(context).chatListCollapseFavouritesTooltip,
                child: Icon(
                  collapsed ? Icons.expand_more : Icons.expand_less,
                  size: 20,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// REQ-FIND-011 (#1574): "New Direct Message" used to be a bare "User ID"
/// text field with no way to find someone by name — you had to already
/// know their exact `@user:server.org`. This searches the homeserver's
/// user directory (debounced, live) by display name or user id, while
/// still accepting a full Matrix ID directly (some target users won't be
/// in the directory at all — a different-server user, or a homeserver with
/// the directory disabled/restricted — so the old capability isn't lost).
class BCUserSearchDialog extends StatefulWidget {
  /// Decoupled from the concrete BareChatBackend (rather than taking it
  /// directly) so this dialog is unit-testable with a fake search function
  /// — the real FFI round-trip has no mocking seam otherwise. See
  /// test/barechat/user_search_dialog_test.dart.
  final Future<List<BCUser>> Function(String query) search;

  /// Turns a raw `mxc://` result avatar into a downloadable URL, the same
  /// way every other avatar in the app does (see BareChatBackend.resolveMxc
  /// callers). Optional and left null in tests — BareChatBackend's
  /// `_auth` is `late` and only initialized by the real app, so a bare
  /// widget test that never touches the backend must not call it eagerly;
  /// BCAvatar already treats a null resolveMxc as "show the raw url" /
  /// falls back to the letter avatar when there's nothing sensible to show.
  final String Function(String mxc)? resolveMxc;

  const BCUserSearchDialog({super.key, required this.search, this.resolveMxc});

  @override
  State<BCUserSearchDialog> createState() => BCUserSearchDialogState();
}

class BCUserSearchDialogState extends State<BCUserSearchDialog> {
  final _ctrl = TextEditingController();
  Timer? _debounce;
  List<BCUser> _results = [];
  bool _loading = false;
  String? _error;
  String _query = '';

  bool get _looksLikeFullUserId =>
      _query.startsWith('@') && _query.contains(':') && _query.length > 3;

  void _onChanged(String v) {
    _debounce?.cancel();
    setState(() => _query = v.trim());
    if (_query.isEmpty) {
      setState(() {
        _results = [];
        _loading = false;
        _error = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(_query));
  }

  Future<void> _search(String query) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await widget.search(query);
      if (!mounted || query != _query)
        return; // stale response from a since-changed query
      setState(() {
        _results = results;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || query != _query) return;
      setState(() {
        _error = L10n.of(context).chatListSearchFailed;
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360, maxHeight: 420),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.chatListNewDirectMessageTitle,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _ctrl,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: l10n.chatListSearchByNameHint,
                  prefixIcon: const Icon(Icons.search, size: 20),
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
                onChanged: _onChanged,
                onSubmitted: (v) {
                  final trimmed = v.trim();
                  if (trimmed.startsWith('@') && trimmed.contains(':')) {
                    Navigator.pop(context, trimmed);
                  }
                },
              ),
              const SizedBox(height: 8),
              Flexible(
                child: _query.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          l10n.chatListTypeNameHint,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          if (_looksLikeFullUserId)
                            ListTile(
                              dense: true,
                              leading: const Icon(Icons.person_outline),
                              title: Text(
                                _query,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(l10n.chatListUseMatrixIdDirectly),
                              onTap: () => Navigator.pop(context, _query),
                            ),
                          if (_loading)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 16),
                              child: Center(
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              ),
                            ),
                          if (_error != null)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                _error!,
                                style: TextStyle(
                                  color: theme.colorScheme.error,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          if (!_loading &&
                              _error == null &&
                              _results.isEmpty &&
                              !_looksLikeFullUserId)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Text(
                                l10n.chatListNoMatchingUsers,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          for (final u in _results)
                            ListTile(
                              dense: true,
                              leading: BCAvatar(
                                radius: 16,
                                avatarUrl: u.avatarUrl,
                                name: u.displayName ?? u.userId,
                                resolveMxc: widget.resolveMxc,
                              ),
                              title: Text(
                                u.displayName ?? u.userId,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: u.displayName != null
                                  ? Text(
                                      u.userId,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    )
                                  : null,
                              onTap: () => Navigator.pop(context, u.userId),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l10n.cancel),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ClearFilters {
  const _ClearFilters();
}

/// Content of the chat list's keyboard-shortcuts sheet. Every row is a key
/// handled by the chat list's own key handlers; room-level shortcuts live in
/// the chat view's own help.
class ChatListShortcutsSheet extends StatelessWidget {
  const ChatListShortcutsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final rows = <(String, String)>[
      ('Ctrl + F', l10n.chatListSearchChatsSemantics),
      ('Ctrl + K', l10n.joinRoom),
      ('Ctrl + N', l10n.chatListNewDmMenuItem),
      ('Ctrl + Shift + N', l10n.chatListNewGroupMenuItem),
      ('Ctrl + Shift + S', l10n.settings),
      ('Esc', l10n.clearSearch),
    ];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.chatViewShortcutsTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            for (final (keys, action) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    SizedBox(
                      width: 160,
                      child: Text(
                        keys,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    Expanded(child: Text(action)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
