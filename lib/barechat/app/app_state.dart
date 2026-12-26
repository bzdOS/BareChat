// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_APP_STATE
/// purpose: Single source of truth for app-level state: settings + services.
///
/// Replaces ad-hoc SharedPreferences reads scattered across UI files.
/// Every value is cached in memory and persisted on write; widgets listen
/// via [ChangeNotifier] instead of manually re-reading prefs.
// END_APP_STATE
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/push_usecase.dart';
import 'package:barechat/barechat/app/settings_keys.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/diag_trace.dart';
import 'package:barechat/barechat/domain/location_beacon_usecase.dart';
import 'package:barechat/barechat/features/media_request.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/notification_decision.dart';
import 'package:barechat/barechat/domain/scheduled_send_usecase.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// REQ-EMOJI-004 (#3163/#3164/#1725): one user-imported sticker pack — a
/// name plus its stickers (name+mxc-url pairs, the same entry shape
/// sticker_manager.dart's import flow already produced). Local/per-device
/// only, not Matrix room state — see [AppState.importedPacks]'s doc
/// comment for why that's the right model here, unlike REQ-EMOJI-006's
/// per-room custom-emoji packs.
class ImportedStickerPack {
  final String name;
  final List<Map<String, String>> stickers;
  ImportedStickerPack({required this.name, required this.stickers});

  Map<String, dynamic> toJson() => {'name': name, 'stickers': stickers};

  factory ImportedStickerPack.fromJson(Map<String, dynamic> json) =>
      ImportedStickerPack(
        name: json['name'] as String? ?? '',
        stickers: ((json['stickers'] as List?) ?? const [])
            .map((s) => Map<String, String>.from(s as Map))
            .toList(),
      );
}

class AppState extends ChangeNotifier {
  static final AppState _instance = AppState._();
  factory AppState() => _instance;
  AppState._();

  final BareChatBackend backend = BareChatBackend();
  PushUseCase? _push;

  /// Push service — single instance, tap handler wired once.
  ///
  /// REQ-AUTH-004/REQ-PUSH-008: also wires the two multi-account push hooks
  /// (see their own doc comments on PushUseCase) to the real AccountManager
  /// on first creation — kept here rather than inside PushUseCase itself so
  /// that file never needs to import AccountManager directly (its own tests
  /// drive these hooks with fakes instead). Merely tearing off
  /// AccountManager's methods here is safe regardless of whether
  /// [AccountManager.load] has run yet: both hooks only read AccountManager's
  /// state when actually CALLED (from a later onNewEndpoint/onMessage), not
  /// at wiring time.
  PushUseCase get push => _push ??= PushUseCase(backend)
    ..sendPusherForAccount = AccountManager().setPusherForAccount
    ..wakeBackgroundAccountForPush =
        AccountManager().wakeBackgroundAccountForPush;

  /// REQ-CALL-001/002/003: real WebRTC call engine — single instance
  /// (enforced by [CallUseCase]'s own singleton factory too), so an
  /// incoming-call subscription set up once here survives navigation.
  CallUseCase get calls => backend.isInitialized
      ? CallUseCase(backend.backend)
      : CallUseCase.current ?? CallUseCase(backend.backend);

  /// REQ-CHAT-047: local "Send Later" scheduler — single instance, started
  /// from [init] once the backend is available.
  ScheduledSendUseCase? _scheduledSend;
  ScheduledSendUseCase get scheduledSend =>
      _scheduledSend ??= ScheduledSendUseCase(backend);

  /// REQ-CHAT-046/REQ-MISC-006: MSC3489 live location sharing — single
  /// instance (like [scheduledSend]) so an active share's timers survive
  /// navigation between the chat list and a room. No `init()`/persistence:
  /// unlike scheduled sends, a beacon's source of truth is Matrix room
  /// state itself, so there's nothing local worth restoring across process
  /// restarts (see location_beacon_usecase.dart's doc comment for the
  /// documented process-liveness scope this implies).
  LocationBeaconUseCase? _locationBeacon;
  MatrixBackend? _beaconCore;
  LocationBeaconUseCase get locationBeacon {
    final core = backend.isInitialized ? backend.backend : _beaconCore;
    if (_locationBeacon == null || !identical(core, _beaconCore)) {
      _beaconCore = core ?? backend.backend;
      _locationBeacon = LocationBeaconUseCase(_beaconCore!);
    }
    return _locationBeacon!;
  }

  /// What goes on by itself under the open account ends before it is left: a
  /// call is hung up and live location stops, both still as that account.
  Future<void> endLiveSessions() async {
    try {
      await CallUseCase.current?.hangUp().timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Call not hung up before leaving the account: $e');
    }
    await _locationBeacon?.stopAll();
  }

  // ── settings cache (generated from requirements/settings.xml) ──────
  final Map<String, bool> _bools = {};
  final Map<String, double> _doubles = {};
  final Map<String, String> _settingStrings = {};

  bool boolOf(String key) {
    final cached = _bools[key];
    if (cached != null) return cached;
    for (final s in kSettings) {
      if (s.key == key) return s.defaultValue == 1;
    }
    return false;
  }

  double doubleOf(String key) {
    final cached = _doubles[key];
    if (cached != null && cached != 0) return cached;
    for (final s in kSettings) {
      // a stored 0 of a setting that starts above it is "back to default":
      // the theme reset writes it, and 0 px text is not a choice
      if (s.key == key && (cached == null || s.min > 0)) {
        return s.unchosen.toDouble();
      }
    }
    return cached ?? 0;
  }

  /// REQ-CALL-003: reads a generated `type="string"` setting (e.g.
  /// `jitsiDomain`, `turnServerUrl`) — the string-typed sibling of
  /// [boolOf]/[doubleOf], added alongside them rather than replacing the
  /// per-field hand-written getters ([locale], [wallpaperPath], etc.) that
  /// predate the settings.xml codegen pipeline.
  String stringOf(String key) {
    final cached = _settingStrings[key];
    if (cached != null) return cached;
    for (final s in kSettings) {
      if (s.key == key) return s.stringDefault;
    }
    return '';
  }

  /// UI locale override (e.g. 'ru', 'en'); empty = follow system.
  String _locale = '';
  String get locale => _locale;
  Future<bool> setLocale(String value) => _keep(
    value,
    () => _locale,
    (v) => _locale = v,
    (p) => p.setString(PrefKeys.appLocale, value),
  );

  // START_KEEP_CHOICE
  /// purpose: Every stored choice goes this way: listeners see [next] at once,
  ///   the disk follows.
  /// output: false when the disk refused; the previous value is back then,
  ///   unless a newer choice has replaced this one.
  Future<bool> _keep<T>(
    T next,
    T Function() read,
    void Function(T) apply,
    Future<bool> Function(SharedPreferences) write,
  ) async {
    final previous = read();
    apply(next);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (await write(prefs)) return true;
      // The plugin's cache already holds the refused value: read the disk.
      await prefs.reload();
    } catch (e) {
      debugPrint('preference write failed: $e');
    }
    if (read() == next) {
      apply(previous);
      notifyListeners();
    }
    return false;
  }
  // END_KEEP_CHOICE

  /// Custom chat wallpaper image path (REQ-MEDIA-012, FC #783/#282) — null
  /// means "no wallpaper, use the plain chat-background color/tint below".
  /// The file itself lives in the app's own documents directory (copied
  /// there by BCThemeSettings when the user picks one, under a fixed name
  /// so re-picking overwrites rather than accumulating old wallpapers); this
  /// only persists *which path* to load, mirroring [_locale]'s pattern.
  String? _wallpaperPath;
  String? get wallpaperPath => _wallpaperPath;
  Future<bool> setWallpaperPath(String? value) => _keep(
    value,
    () => _wallpaperPath,
    (v) => _wallpaperPath = v,
    (p) => value == null
        ? p.remove(PrefKeys.wallpaperPath)
        : p.setString(PrefKeys.wallpaperPath, value),
  );

  /// App lock (PIN on launch/resume) — REQ-MISC-002, REQ-PLAT-017/018.
  /// The toggle lives here like [_locale]; the PIN itself never does — it's
  /// only ever in secure storage (see AppLockUseCase).
  bool _appLockEnabled = false;
  bool get appLockEnabled => _appLockEnabled;
  Future<bool> setAppLockEnabled(bool value) => _keep(
    value,
    () => _appLockEnabled,
    (v) => _appLockEnabled = v,
    (p) => p.setBool('app_lock_enabled', value),
  );

  /// Whether biometric unlock is offered as an alternative to the PIN,
  /// gated behind [appLockEnabled] (REQ-PLAT-018).
  bool _appLockBiometricEnabled = false;
  bool get appLockBiometricEnabled => _appLockBiometricEnabled;
  Future<bool> setAppLockBiometricEnabled(bool value) => _keep(
    value,
    () => _appLockBiometricEnabled,
    (v) => _appLockBiometricEnabled = v,
    (p) => p.setBool('app_lock_biometric_enabled', value),
  );

  /// Muted rooms (roomId → muted). A cache of the server push-rule mode (the
  /// only source of truth, see [setMuted]); never persisted locally.
  final Map<String, bool> _muted = {};
  bool isMuted(String roomId) => _muted[roomId] ?? false;

  /// Rooms set to "mentions only" notifications (roomId → true).
  final Map<String, bool> _mentionsOnly = {};
  bool isMentionsOnly(String roomId) => _mentionsOnly[roomId] ?? false;

  /// Per-room notification sound override (roomId → 'default'|'silent'),
  /// empty/absent = inherit [notificationSound] (#1930).
  final Map<String, String> _roomSound = {};
  String roomSound(String roomId) => _roomSound[roomId] ?? '';
  Future<bool> setRoomSound(String roomId, String sound) => _keep(
    sound,
    () => roomSound(roomId),
    (v) => _roomSound[roomId] = v,
    (p) => p.setString('sound_$roomId', sound),
  );

  /// App-wide default notification sound: 'default' or 'silent' (#1556/#1636).
  String _notificationSound = 'default';
  String get notificationSound => _notificationSound;
  Future<bool> setNotificationSound(String value) => _keep(
    value,
    () => _notificationSound,
    (v) => _notificationSound = v,
    (p) => p.setString('notification_sound', value),
  );

  /// The user chose "Continue without an account" on the sign-in form: with no
  /// Matrix session the next start opens the chat shell (the agent's chats,
  /// settings, "Add account") instead of the sign-in form. A sign-in clears it,
  /// so after a later logout the form is what shows again.
  bool _localMode = false;
  bool get localMode => _localMode;
  Future<void> setLocalMode(bool value) async {
    if (_localMode == value) return;
    _localMode = value;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(PrefKeys.localMode, value);
  }

  /// "Do not show again" for the push-not-available dialog (#2320/#2374).
  bool _pushUnavailableDialogDismissed = false;
  bool get pushUnavailableDialogDismissed => _pushUnavailableDialogDismissed;
  Future<void> setPushUnavailableDialogDismissed(bool v) async {
    _pushUnavailableDialogDismissed = v;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(
      'push_unavailable_dialog_dismissed',
      v,
    );
  }

  /// REQ-PUSH-012: the room currently on screen (BCChatView mounted for it),
  /// or null when no room view is open (room list, settings, etc.). Session-
  /// only, never persisted — read by SyncUseCase so it can suppress *only*
  /// the room actually being viewed while the app is foregrounded, not
  /// every room (see SyncUseCase._poll's `suppressed` calculation) — so a
  /// message arriving in a different room while this one is open still
  /// notifies, matching the requirement's own verify text ("send a message
  /// to a different room and confirm its notification does arrive").
  /// Deliberately skips notifyListeners(): nothing renders from this value,
  /// it's read once per poll by SyncUseCase, so rebuilding every widget
  /// listening to AppState on every room open/close would be pure waste.
  String? activeRoomId;

  /// Rooms explicitly marked unread.
  final Set<String> _unreadRooms = {};
  Set<String> get unreadRooms => _unreadRooms;

  /// Room list organization (REQ-ROOM-028): user-defined folders (roomId →
  /// folder name) and the collapsed state of the spaces filter's list.
  final Map<String, String> _roomFolders = {};
  Map<String, String> get roomFolders => _roomFolders;
  String? folderOf(String roomId) => _roomFolders[roomId];
  Set<String> get folderNames => _roomFolders.values.toSet();

  /// REQ-CHAT-015 (FluffyChat issue #163, "/alias command for aliasing
  /// commands"): user-defined slash-command aliases (alias name → the
  /// command text it expands to, e.g. `'afk' -> 'nick AFK'`), keyed
  /// lower-case. Purely a client-side, per-device convenience (like
  /// [_roomFolders] above) — not a Matrix concept, so it isn't synced
  /// across devices/accounts. See chat_view.dart's `_handleSlashCommand`
  /// for where this actually gets expanded.
  final Map<String, String> _slashAliases = {};
  Map<String, String> get slashAliases => Map.unmodifiable(_slashAliases);
  String? aliasExpansion(String name) => _slashAliases[name.toLowerCase()];

  /// Defines (or removes, when [expansion] is empty/blank) the alias
  /// [name] → [expansion]. [name] is case-insensitive and never itself
  /// includes the leading `/`; [expansion] may or may not include one
  /// (chat_view.dart's expansion normalizes either form).
  Future<void> setSlashAlias(String name, String expansion) async {
    final key = name.trim().toLowerCase();
    if (key.isEmpty) return;
    if (expansion.trim().isEmpty) {
      _slashAliases.remove(key);
    } else {
      _slashAliases[key] = expansion.trim();
    }
    notifyListeners();
    final encoded = _slashAliases.entries
        .map((e) => '${e.key} ${e.value}')
        .toList();
    (await SharedPreferences.getInstance()).setStringList(
      'slash_aliases',
      encoded,
    );
  }

  Future<void> removeSlashAlias(String name) => setSlashAlias(name, '');

  /// REQ-MISC-010: purely client-side per-contact nicknames (userId →
  /// nickname) — a local personalization, like [roomFolders] above, never
  /// synced to Matrix (a Matrix `m.room.member` displayname is a claim the
  /// SENDER makes about themselves; this is the opposite — a label the
  /// VIEWER attaches, visible only in this client, for themselves or any
  /// other user). Consumed via `resolveNickname` (ui/utils.dart) at the
  /// message-bubble sender header and the member list.
  final Map<String, String> _nicknames = {};
  Map<String, String> get nicknames => _nicknames;
  String? nicknameFor(String userId) => _nicknames[userId];

  /// Set (or clear, with `nickname == null`/empty) a local nickname for
  /// [userId]. Mirrors [setRoomFolder]'s shape exactly. A nickname that could
  /// not be stored is taken back.
  Future<void> setNickname(String userId, String? nickname) async {
    final before = _nicknames[userId];
    final name = nickname?.trim() ?? '';
    void show(String? value) {
      if (value == null || value.isEmpty) {
        _nicknames.remove(userId);
      } else {
        _nicknames[userId] = value;
      }
      notifyListeners();
    }

    show(name);
    try {
      final loading = nicknamesLoaded;
      if (loading != null) {
        await loading;
        show(name);
      }
      await DeviceRecords.instance.apply([
        name.isEmpty
            ? RecordOp.delete(_nicknameKind, userId)
            : RecordOp.put(_nicknameKind, userId, name),
      ]);
    } catch (e) {
      debugPrint('BareChat: nickname not stored (${e.runtimeType})');
      show(before);
    }
  }

  static const _nicknameKind = 'nickname';

  /// The read of the stored nicknames while it runs.
  Future<void>? nicknamesLoaded;
  bool _nicknamesMissing = false;

  void _readNicknames(SharedPreferences p) {
    late final Future<void> read;
    read = _loadNicknames(p).whenComplete(() {
      if (identical(nicknamesLoaded, read)) nicknamesLoaded = null;
    });
    nicknamesLoaded = read;
  }

  // START_APP_STATE_NICKNAMES
  /// purpose: read the nicknames from the device records, moving the list of
  ///   earlier builds there first.
  /// sideEffects: notifies listeners. While the records are unreachable there
  ///   are no nicknames; the first call that reaches them reads them.
  Future<void> _loadNicknames(SharedPreferences p) async {
    const prefsKey = 'contact_nicknames';
    try {
      final records = DeviceRecords.instance;
      await records.movePrefs(p, _nicknameKind, const [prefsKey], () {
        return [
          for (final entry in p.getStringList(prefsKey) ?? const <String>[])
            if (entry.indexOf(' ') case final i
                when i > 0 && i < entry.length - 1)
              RecordOp.put(
                _nicknameKind,
                entry.substring(0, i),
                entry.substring(i + 1),
              ),
        ];
      });
      final stored = await records.list(_nicknameKind);
      _nicknames
        ..clear()
        ..addAll(stored);
      _nicknamesMissing = false;
      notifyListeners();
    } catch (e) {
      debugPrint('BareChat: nicknames not read (${e.runtimeType})');
      if (!_nicknamesMissing) {
        _nicknamesMissing = true;
        final state = DeviceRecords.instance.unavailable;
        void again() {
          if (state.value) return;
          state.removeListener(again);
          _readNicknames(p);
        }

        state.addListener(again);
      }
    }
  }
  // END_APP_STATE_NICKNAMES

  bool _spacesSectionCollapsed = false;
  bool get spacesSectionCollapsed => _spacesSectionCollapsed;

  /// REQ-THEME-006: collapsed state of the room list's "Favourites" section
  /// header (shown above the favourite rooms in the unfiltered/"all" list,
  /// same idea as [spacesSectionCollapsed] above).
  bool _favouritesSectionCollapsed = false;
  bool get favouritesSectionCollapsed => _favouritesSectionCollapsed;

  /// Manually-dragged room/space order (REQ-ROOM-003), most-preferred first.
  /// Persisted independently of whichever filter/sort is active so it
  /// survives closing and reopening the app.
  final List<String> _customOrder = [];
  List<String> get customOrder => _customOrder;

  /// REQ-ROOM-003: whether "Manual order" mode (drag-to-reorder overriding
  /// the recency/unread/favourite sort) is the *active* view, persisted
  /// separately from [_customOrder] itself — the saved order data always
  /// persists, but whether it's actually applied is a separate toggle that
  /// must also survive an app restart for REQ-ROOM-003's verify clause
  /// ("move a room to a new position; verify the order persists after
  /// closing and reopening the app") to hold.
  bool _manualOrder = false;
  bool get manualOrder => _manualOrder;
  Future<void> setManualOrder(bool value) async {
    _manualOrder = value;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(
      PrefKeys.manualOrder,
      value,
    );
  }

  /// REQ-ROOM-028: which room-list category filter (all/direct/groups/...)
  /// is selected, stored as the `BCChatFilter` enum's `.name` string so this
  /// file doesn't need to import the UI-layer enum. Restored on the next
  /// cold start so "Direct" or "Groups" stays selected across a restart,
  /// per the requirement's third verify clause.
  String _roomListFilter = 'all';
  String get roomListFilter => _roomListFilter;
  Future<void> setRoomListFilter(String value) async {
    _roomListFilter = value;
    notifyListeners();
    (await SharedPreferences.getInstance()).setString(
      PrefKeys.roomListFilter,
      value,
    );
  }

  /// REQ-ROOM-010: a one-shot, in-memory (never persisted) request for the
  /// room list to switch its active filter, raised from a *different*,
  /// already-mounted screen (e.g. a "Spaces" button inside `BCChatView`)
  /// rather than only ever set locally by direct user interaction on the
  /// chat list itself as `roomListFilter` above is. `BCChatList`'s own
  /// `State` is never disposed while a room is open on top of it (see
  /// REQ-ROOM-006), so it can react to this the moment it's raised instead
  /// of only picking it up on the next cold start. Deliberately not reusing
  /// `roomListFilter`/`setRoomListFilter` for this: that value is meant to
  /// reflect the user's last deliberate filter choice and persists across
  /// restarts, while an "always jump to Spaces from here" button must not
  /// silently overwrite that remembered preference for next time — only
  /// nudge the *current* screen once. Consumed (read-and-cleared) by
  /// `BCChatListController._onAppState` so it fires exactly once per
  /// request, not on every subsequent unrelated `AppState` notification.
  String? _pendingFilterJump;
  void requestFilterJump(String filter) {
    _pendingFilterJump = filter;
    notifyListeners();
  }

  /// Reads and clears the pending jump request, if any.
  String? consumePendingFilterJump() {
    final jump = _pendingFilterJump;
    _pendingFilterJump = null;
    return jump;
  }

  /// Recently used stickers (mxc urls, most recent first).
  final List<String> _recentStickers = [];
  List<String> get recentStickers => _recentStickers;

  /// REQ-EMOJI-014: deliberately-saved stickers, most-recently-saved first.
  /// Genuinely separate from [_recentStickers]: recent is auto-populated
  /// every time a sticker is *sent* from the picker, while this list only
  /// ever changes via an explicit user action (e.g. "Save sticker" on a
  /// received sticker in the timeline — see message_bubble.dart) so it
  /// stays a deliberate collection rather than incidental usage history.
  final List<String> _savedStickers = [];
  List<String> get savedStickers => _savedStickers;

  /// REQ-EMOJI-004 (#3163/#3164/#1725): user-imported sticker packs (from
  /// sticker_manager.dart's "Import .zip" flow) — a local, per-device,
  /// cross-session collection, deliberately NOT modeled as Matrix room
  /// state. Unlike REQ-EMOJI-006's per-room custom-emoji packs
  /// (`im.pony.halloween_emotes`, which need write access to a specific
  /// room and are visible to everyone in it), an imported pack is the
  /// importing user's own personal sticker collection — sticker_manager
  /// .dart's own `roomId` constructor param was never even referenced by
  /// the old import code, confirming imports were never conceptually
  /// room-scoped. Modeled the same way this app already models other
  /// personal, cross-session sticker state ([recentStickers]/
  /// [savedStickers] above).
  final List<ImportedStickerPack> _importedPacks = [];
  List<ImportedStickerPack> get importedPacks =>
      List.unmodifiable(_importedPacks);

  Future<void> _persistImportedPacks() async {
    final encoded = jsonEncode(_importedPacks.map((p) => p.toJson()).toList());
    (await SharedPreferences.getInstance()).setString(
      'imported_sticker_packs',
      encoded,
    );
  }

  /// Whether a pack with exactly this name already exists — the identity
  /// check the "Attempt to import a pack with a duplicate name" dialog
  /// (Replace/Skip All) needs before importing.
  bool hasImportedPackNamed(String name) =>
      _importedPacks.any((p) => p.name == name);

  /// Adds [pack], or — when [replaceIfExists] is true, the "Replace"
  /// branch of the duplicate-name dialog — overwrites the existing pack of
  /// the same name in place (preserving its position rather than moving it
  /// to the end). A duplicate name with [replaceIfExists] false is a
  /// no-op safety net; the real "Skip All" behavior is the caller simply
  /// not calling this at all once the user picks Skip.
  Future<void> addImportedPack(
    ImportedStickerPack pack, {
    bool replaceIfExists = false,
  }) async {
    final i = _importedPacks.indexWhere((p) => p.name == pack.name);
    if (i >= 0) {
      if (!replaceIfExists) return;
      _importedPacks[i] = pack;
    } else {
      _importedPacks.add(pack);
    }
    notifyListeners();
    await _persistImportedPacks();
  }

  Future<void> removeImportedPack(String name) async {
    if (!_importedPacks.any((p) => p.name == name)) return;
    _importedPacks.removeWhere((p) => p.name == name);
    notifyListeners();
    await _persistImportedPacks();
  }

  Future<void> clearImportedPacks() async {
    if (_importedPacks.isEmpty) return;
    _importedPacks.clear();
    notifyListeners();
    (await SharedPreferences.getInstance()).remove('imported_sticker_packs');
  }

  /// REQ-EMOJI-004: "Rearrange pack order in settings; changes persist" —
  /// same pattern as [setCustomOrder] for the room list. Any pack not
  /// named in [namesInOrder] (shouldn't happen from the UI, which always
  /// reorders the full list) keeps its relative order at the end rather
  /// than silently disappearing.
  Future<void> reorderImportedPacks(List<String> namesInOrder) async {
    final byName = {for (final p in _importedPacks) p.name: p};
    final reordered = <ImportedStickerPack>[
      for (final n in namesInOrder)
        if (byName.containsKey(n)) byName[n]!,
    ];
    for (final p in _importedPacks) {
      if (!namesInOrder.contains(p.name)) reordered.add(p);
    }
    _importedPacks
      ..clear()
      ..addAll(reordered);
    notifyListeners();
    await _persistImportedPacks();
  }

  String _syncError = '';
  String get syncError => _syncError;

  bool _loading = true;
  bool get initialLoading => _loading;

  /// Call once at startup — loads persisted state and boots the backend.
  Future<void> init({String? dbPath}) async {
    diagTrace('A1 backend.init start');
    await backend.init(dbPath: dbPath);
    diagTrace('A2 backend.init done');
    // REQ-CALL-002: (re-)subscribe the call engine to this backend's sync
    // stream — must happen after every backend.init() (also called
    // directly by AccountManager.switchTo on account switch, see there),
    // since backend.init() replaces the underlying SyncUseCase instance
    // whose call-signal stream a prior subscription would otherwise go
    // stale against.
    unawaited(calls.init());
    diagTrace('A3 before SharedPreferences');
    final p = await SharedPreferences.getInstance();
    diagTrace('A4 prefs ok');
    for (final s in kSettings) {
      switch (s.type) {
        case 'bool':
          _bools[s.key] = p.getBool(s.key) ?? (s.defaultValue == 1);
        case 'string':
          _settingStrings[s.key] = p.getString(s.key) ?? s.stringDefault;
        default:
          _doubles[s.key] = p.getDouble(s.key) ?? s.unchosen.toDouble();
      }
    }
    _recentStickers
      ..clear()
      ..addAll((p.getStringList('recent_stickers') ?? []).map(mxcOfDownloadAddress));
    _savedStickers
      ..clear()
      ..addAll((p.getStringList('saved_stickers') ?? []).map(mxcOfDownloadAddress));
    _importedPacks.clear();
    final importedPacksJson = p.getString('imported_sticker_packs');
    if (importedPacksJson != null && importedPacksJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(importedPacksJson) as List;
        _importedPacks.addAll(
          decoded.map(
            (e) => ImportedStickerPack.fromJson(e as Map<String, dynamic>),
          ),
        );
      } catch (_) {
        // Corrupt/unrecognized JSON from a future format change — treat as
        // "no imported packs yet" rather than crashing startup over it.
      }
    }
    _recentEmoji
      ..clear()
      ..addAll(p.getStringList('recent_emoji') ?? []);
    _reactionFrequency.clear();
    for (final entry in p.getStringList('reaction_frequency') ?? const []) {
      final i = entry.lastIndexOf(' ');
      if (i > 0 && i < entry.length - 1) {
        final count = int.tryParse(entry.substring(i + 1));
        if (count != null) _reactionFrequency[entry.substring(0, i)] = count;
      }
    }
    _unreadRooms.addAll(p.getStringList(PrefKeys.unreadRooms) ?? []);
    for (final entry in p.getStringList('room_folders') ?? const []) {
      final i = entry.indexOf(' ');
      if (i > 0 && i < entry.length - 1) {
        _roomFolders[entry.substring(0, i)] = entry.substring(i + 1);
      }
    }
    for (final entry in p.getStringList('slash_aliases') ?? const []) {
      final i = entry.indexOf(' ');
      if (i > 0 && i < entry.length - 1) {
        _slashAliases[entry.substring(0, i)] = entry.substring(i + 1);
      }
    }
    _nicknames.clear();
    _readNicknames(p);
    _spacesSectionCollapsed = p.getBool('spaces_section_collapsed') ?? false;
    _favouritesSectionCollapsed =
        p.getBool('favourites_section_collapsed') ?? false;
    _customOrder.addAll(p.getStringList('custom_room_order') ?? const []);
    _manualOrder = p.getBool(PrefKeys.manualOrder) ?? false;
    _roomListFilter = p.getString(PrefKeys.roomListFilter) ?? 'all';
    _locale = p.getString(PrefKeys.appLocale) ?? '';
    _wallpaperPath = p.getString(PrefKeys.wallpaperPath);
    _appLockEnabled = p.getBool('app_lock_enabled') ?? false;
    _localMode = p.getBool(PrefKeys.localMode) ?? false;
    _appLockBiometricEnabled = p.getBool('app_lock_biometric_enabled') ?? false;
    _notificationSound = p.getString('notification_sound') ?? 'default';
    _pushUnavailableDialogDismissed =
        p.getBool('push_unavailable_dialog_dismissed') ?? false;
    for (final room in backend.rooms) {
      _roomSound[room.id] = p.getString('sound_${room.id}') ?? '';
    }
    notifyListeners();
    // REQ-CHAT-047: resume any "send later" messages queued before this
    // process started (including ones that came due while it was closed).
    unawaited(scheduledSend.init());
  }

  // ── setters ─────────────────────────────────────────────────────
  Future<bool> setBool(String key, bool v) => _keep(
    v,
    () => boolOf(key),
    (x) => _bools[key] = x,
    (p) => p.setBool(key, v),
  );

  Future<bool> setDouble(String key, double v) => _keep(
    v,
    () => doubleOf(key),
    (x) => _doubles[key] = x,
    (p) => p.setDouble(key, v),
  );

  /// Setter for a generated `type="string"` setting (REQ-CALL-003) — see
  /// [stringOf]. Named distinctly from [SharedPreferences.setString] (which
  /// this calls into) only in the sense that it also updates the in-memory
  /// cache and notifies listeners, mirroring [setBool]/[setDouble].
  Future<bool> setString(String key, String v) => _keep(
    v,
    () => stringOf(key),
    (x) => _settingStrings[key] = x,
    (p) => p.setString(key, v),
  );

  /// Mute/unmute a room. The server push rule is the only source of truth:
  /// the in-memory flags are a cache that changes at once so the UI answers
  /// instantly, the rule is written right after.
  Future<bool> setMuted(String roomId, bool muted) =>
      _setMode(roomId, muted ? 'mute' : null);

  /// Set "mentions only" notifications for a room (server push rule).
  Future<bool> setMentionsOnly(String roomId, bool enabled) =>
      _setMode(roomId, enabled ? 'mentions' : null);

  /// Apply [mode] (`'mute'`, `'mentions'` or null for the default) to the
  /// in-memory flags and write it to the server. A refused write puts the
  /// previous mode back (unless a newer choice has replaced this one) and
  /// marks the room stale, so the next [refreshMuted] reads the server.
  Future<bool> _setMode(String roomId, String? mode) async {
    final previous = isMuted(roomId)
        ? 'mute'
        : isMentionsOnly(roomId)
        ? 'mentions'
        : null;
    final generation = (_modeGeneration[roomId] ?? 0) + 1;
    _modeGeneration[roomId] = generation;
    _applyModeFlags(roomId, mode);
    final ok = await _syncNotificationMode(roomId, mode);
    if (ok) {
      _notificationModeLoaded.add(roomId);
    } else {
      _notificationModeLoaded.remove(roomId);
      if (_modeGeneration[roomId] == generation) {
        _applyModeFlags(roomId, previous);
      }
    }
    return ok;
  }

  void _applyModeFlags(String roomId, String? mode) {
    _muted[roomId] = mode == 'mute';
    _mentionsOnly[roomId] = mode == 'mentions';
    for (final room in backend.rooms) {
      if (room.id == roomId) room.isMuted = mode == 'mute';
    }
    notifyListeners();
  }

  /// Push the current local mode to the server. `mode` is 'mute', 'mentions'
  /// or null (restore the default). True when the server accepted it.
  Future<bool> _syncNotificationMode(String roomId, String? mode) async {
    try {
      final b = backend;
      if (mode == 'mute') {
        await b.setRoomNotificationMode(roomId, 'mute');
      } else if (mode == 'mentions') {
        await b.setRoomNotificationMode(roomId, 'mentions');
      } else {
        BCRoom? room;
        for (final r in b.rooms) {
          if (r.id == roomId) {
            room = r;
            break;
          }
        }
        await b.unmuteRoom(
          roomId,
          room?.isEncrypted ?? false,
          room?.isDirectChat ?? false,
        );
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Mark/unmark a room as favourite. Mirrors the server-side m.favourite tag
  /// (best-effort async) and updates the local model immediately.
  Future<void> setFavourite(String roomId, bool favourite) async {
    bool? previous;
    for (final room in backend.rooms) {
      if (room.id == roomId) {
        previous = room.isFavourite;
        room.isFavourite = favourite;
      }
    }
    notifyListeners();
    try {
      await backend.setRoomFavourite(roomId, favourite);
    } catch (e) {
      // The optimistic local flag above was never actually confirmed by the
      // server — revert it and rethrow so a caller (chat_view.dart's
      // _toggleFavourite) can tell the user the change didn't stick, instead
      // of the UI silently keeping a state the server rejected.
      if (previous != null) {
        for (final room in backend.rooms) {
          if (room.id == roomId) room.isFavourite = previous;
        }
        notifyListeners();
      }
      debugPrint('AppState: setFavourite($roomId, $favourite) failed: $e');
      rethrow;
    }
  }

  /// Mark/unmark a room as low-priority (REQ-ROOM-029). Mirrors the
  /// server-side m.lowpriority tag (best-effort async, like [setFavourite])
  /// and updates the local model immediately so the "hide low-priority
  /// rooms" filter in the chat list reacts without waiting for a sync.
  Future<void> setLowPriority(String roomId, bool lowPriority) async {
    for (final room in backend.rooms) {
      if (room.id == roomId) room.isLowPriority = lowPriority;
    }
    notifyListeners();
    try {
      await backend.setRoomLowPriority(roomId, lowPriority);
    } catch (_) {
      // best-effort; local flag already applied
    }
  }

  /// Mark/unmark a room as archived (REQ-ROOM-030/REQ-FIND-009). Mirrors the
  /// server-side custom `im.barechat.archived` tag (best-effort async, like
  /// [setFavourite]/[setLowPriority]) and updates the local model
  /// immediately so the "Archived" chat-list filter reacts without waiting
  /// for a sync.
  Future<void> setArchived(String roomId, bool archived) async {
    for (final room in backend.rooms) {
      if (room.id == roomId) room.isArchived = archived;
    }
    notifyListeners();
    try {
      await backend.setRoomArchived(roomId, archived);
    } catch (_) {
      // best-effort; local flag already applied
    }
  }

  /// Load the server push-rule mode of a room into the in-memory flags (the
  /// default mode clears them). Returns true when a user-defined mode was
  /// found; false when none exists or the core could not be asked.
  ///
  /// An answer asked for before the user changed the mode locally (see
  /// [_setMode]) is stale: it is dropped instead of overwriting the newer
  /// local choice.
  Future<bool> syncFromServer(String roomId) async {
    final generation = _modeGeneration[roomId] ?? 0;
    try {
      final mode = await backend.getRoomNotificationMode(roomId);
      if ((_modeGeneration[roomId] ?? 0) != generation) return mode != null;
      _applyModeFlags(
        roomId,
        mode == 'mute' || mode == 'mentions' ? mode : null,
      );
      return mode != null;
    } catch (_) {
      return false;
    }
  }

  /// Toggle explicit "mark unread" for a room.
  Future<void> toggleUnread(String roomId) async {
    if (_unreadRooms.contains(roomId)) {
      _unreadRooms.remove(roomId);
    } else {
      _unreadRooms.add(roomId);
    }
    notifyListeners();
    (await SharedPreferences.getInstance()).setStringList(
      PrefKeys.unreadRooms,
      _unreadRooms.toList(),
    );
  }

  /// Clear all manually marked-unread rooms (FC #541).
  Future<void> clearUnreadRooms() async {
    _unreadRooms.clear();
    notifyListeners();
    (await SharedPreferences.getInstance()).setStringList(
      PrefKeys.unreadRooms,
      _unreadRooms.toList(),
    );
  }

  /// Assign (or clear, with `folder == null`/empty) a room's folder
  /// (REQ-ROOM-028) — purely a client-side room-list organization; not a
  /// Matrix concept, so it isn't synced across devices/accounts.
  Future<void> setRoomFolder(String roomId, String? folder) async {
    if (folder == null || folder.trim().isEmpty) {
      _roomFolders.remove(roomId);
    } else {
      _roomFolders[roomId] = folder.trim();
    }
    notifyListeners();
    final encoded = _roomFolders.entries
        .map((e) => '${e.key} ${e.value}')
        .toList();
    (await SharedPreferences.getInstance()).setStringList(
      'room_folders',
      encoded,
    );
  }

  /// Collapse/expand the spaces section of the chat list (REQ-ROOM-022).
  Future<void> setSpacesSectionCollapsed(bool collapsed) async {
    _spacesSectionCollapsed = collapsed;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(
      'spaces_section_collapsed',
      collapsed,
    );
  }

  Future<void> setFavouritesSectionCollapsed(bool collapsed) async {
    _favouritesSectionCollapsed = collapsed;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool(
      'favourites_section_collapsed',
      collapsed,
    );
  }

  /// Persist a full manual room order (REQ-ROOM-003) — e.g. after a drag
  /// reorder in the chat list. Room ids not present in [order] simply have
  /// no manual position and fall in after the ones that do.
  Future<void> setCustomOrder(List<String> order) async {
    _customOrder
      ..clear()
      ..addAll(order);
    notifyListeners();
    (await SharedPreferences.getInstance()).setStringList(
      'custom_room_order',
      _customOrder,
    );
  }

  /// Record a sticker as recently used (dedup, cap at 24).
  Future<void> addRecentSticker(String url) async {
    _recentStickers
      ..remove(url)
      ..insert(0, url);
    if (_recentStickers.length > 24)
      _recentStickers.removeRange(24, _recentStickers.length);
    notifyListeners();
    (await SharedPreferences.getInstance()).setStringList(
      'recent_stickers',
      _recentStickers,
    );
  }

  Future<void> clearRecentStickers() async {
    _recentStickers.clear();
    notifyListeners();
    (await SharedPreferences.getInstance()).remove('recent_stickers');
  }

  /// Save a sticker to the persistent "Saved" collection (REQ-EMOJI-014).
  /// Deduped (no-op if already saved) and capped at 200 so a long-lived
  /// install doesn't grow the SharedPreferences list unbounded.
  Future<void> addSavedSticker(String url) async {
    if (url.isEmpty || _savedStickers.contains(url)) return;
    _savedStickers.insert(0, url);
    if (_savedStickers.length > 200)
      _savedStickers.removeRange(200, _savedStickers.length);
    notifyListeners();
    (await SharedPreferences.getInstance()).setStringList(
      'saved_stickers',
      _savedStickers,
    );
  }

  Future<void> removeSavedSticker(String url) async {
    if (!_savedStickers.remove(url)) return;
    notifyListeners();
    (await SharedPreferences.getInstance()).setStringList(
      'saved_stickers',
      _savedStickers,
    );
  }

  Future<void> clearSavedStickers() async {
    _savedStickers.clear();
    notifyListeners();
    (await SharedPreferences.getInstance()).remove('saved_stickers');
  }

  /// Recently used emoji (most recent first, dedup, cap at 36).
  final List<String> _recentEmoji = [];
  List<String> get recentEmoji => _recentEmoji;

  Future<void> addRecentEmoji(String emoji) async {
    _recentEmoji
      ..remove(emoji)
      ..insert(0, emoji);
    if (_recentEmoji.length > 36)
      _recentEmoji.removeRange(36, _recentEmoji.length);
    notifyListeners();
    (await SharedPreferences.getInstance()).setStringList(
      'recent_emoji',
      _recentEmoji,
    );
  }

  Future<void> clearRecentEmoji() async {
    _recentEmoji.clear();
    notifyListeners();
    (await SharedPreferences.getInstance()).remove('recent_emoji');
  }

  /// REQ-EMOJI-001: how many times the user has reacted with each emoji key
  /// (only ever incremented by [recordReactionUsed] — genuinely usage-derived,
  /// unlike the old `_commonReactions`/`_quickReactions` hardcoded lists).
  final Map<String, int> _reactionFrequency = {};

  /// The user's own reaction keys, most-used first (ties keep their
  /// insertion order, i.e. whichever was first *recorded*). Empty until the
  /// user has reacted with anything at all.
  List<String> get reactionFrequencyRanking {
    final entries = _reactionFrequency.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.map((e) => e.key).toList();
  }

  /// REQ-EMOJI-001: a "frequent reactions" row — the user's own most-used
  /// reaction keys first, backfilled with [fallback] (skipping anything
  /// already included) so a user with no history yet still sees a sensible,
  /// non-sparse row, capped at [take] entries total.
  List<String> frequentReactions(List<String> fallback, {int take = 10}) {
    final result = List<String>.of(reactionFrequencyRanking);
    for (final e in fallback) {
      if (result.length >= take) break;
      if (!result.contains(e)) result.add(e);
    }
    return result.length > take ? result.sublist(0, take) : result;
  }

  /// Record one successful reaction-*add* (never called for an unreact) —
  /// see [ChatController.toggleReaction].
  Future<void> recordReactionUsed(String emoji) async {
    _reactionFrequency[emoji] = (_reactionFrequency[emoji] ?? 0) + 1;
    notifyListeners();
    final encoded = _reactionFrequency.entries
        .map((e) => '${e.key} ${e.value}')
        .toList();
    (await SharedPreferences.getInstance()).setStringList(
      'reaction_frequency',
      encoded,
    );
  }

  Future<void> clearReactionFrequency() async {
    _reactionFrequency.clear();
    notifyListeners();
    (await SharedPreferences.getInstance()).remove('reaction_frequency');
  }

  bool _notificationMigrationStarted = false;
  final Set<String> _notificationModeLoaded = {};

  /// Per room, how many local mode changes ([_setMode]) were made. A server
  /// read compares it before and after its await to detect a stale answer.
  final Map<String, int> _modeGeneration = {};

  /// Refresh mute flags for new/unknown rooms (after sync adds rooms): once per
  /// process (after the first sync gave rooms) the old local flags move to
  /// the server ([migrateLocalNotificationModes]); every room not yet read
  /// gets its flags from the server push-rule mode.
  void refreshMuted() {
    final rooms = backend.rooms.toList();
    if (rooms.isEmpty) return;
    unawaited(() async {
      if (!_notificationMigrationStarted) {
        _notificationMigrationStarted = true;
        await migrateLocalNotificationModes(
          await SharedPreferences.getInstance(),
          backend.backend,
        );
      }
      for (final room in rooms) {
        if (_notificationModeLoaded.add(room.id)) {
          await syncFromServer(room.id);
        }
        if (!_roomSound.containsKey(room.id)) {
          _roomSound[room.id] =
              (await SharedPreferences.getInstance()).getString(
                'sound_${room.id}',
              ) ??
              '';
        }
      }
    }());
  }

  /// Forward sync state from backend listeners.
  void onSyncTick({bool? initialLoading, String? error}) {
    if (initialLoading != null) _loading = initialLoading;
    if (error != null) _syncError = error;
    notifyListeners();
  }
}
