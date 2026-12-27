// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ACCOUNT_MANAGER
/// purpose: Multi-account support (#3277).
///
/// Each account is backed by its own SQLite store (matrix-rust-sdk restores
/// the session from the db on init). Exactly one account is "active" at a
/// time — its session lives in the app-wide [BareChatBackend] singleton,
/// which every UI screen (chat list, chat view, settings, ...) addresses
/// directly, so only ONE account is ever displayed on screen at once.
///
/// REQ-AUTH-004/REQ-PUSH-008: every OTHER signed-in account still gets its
/// own live [BackgroundAccountSession] (a distinct, independent
/// RustSdkBackend + SyncUseCase pair against that account's own on-disk
/// store) so it keeps syncing and producing notifications the whole time —
/// switching which account is "active" (via [switchTo]) hands the
/// previously-active account off to a background session instead of
/// disposing it, and promotes the target account's background session (if
/// any) back to the foreground singleton. This supersedes the old design,
/// which disposed the previous account's backend entirely on every switch —
/// see this file's git history for that design and why it left every
/// account but the active one dark (no sync, no notifications).
// END_ACCOUNT_MANAGER
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:barechat/barechat/app/unsent_reply.dart';
import 'package:barechat/barechat/app/open_store.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/app_dirs.dart';
import 'dart:async';
import 'dart:io';
import 'package:barechat/barechat/app/account_record.dart';
import 'package:barechat/barechat/app/account_records.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/account_store_path.dart';
import 'package:barechat/barechat/app/background_account_session.dart';
import 'package:barechat/barechat/app/restore_log.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Account {
  final String userId;
  final String homeserver;
  final String dbPath;
  Account({
    required this.userId,
    required this.homeserver,
    required this.dbPath,
  });
}

class AccountManager extends ChangeNotifier {
  static final AccountManager _instance = AccountManager._();
  factory AccountManager() => _instance;
  AccountManager._();

  /// Test-only reset: clears the in-memory registry so a test starts from a
  /// clean state. The registry is also persisted in SharedPreferences, so
  /// callers should clear those (SharedPreferences.setMockInitialValues({}))
  /// before calling this. Marked visibleForTesting to keep production code
  /// honest.
  @visibleForTesting
  static void resetForTest() {
    _instance._accounts = [];
    _instance._activeIndex = 0;
    _instance.pendingReauth = null;
    // An opening a finished test left behind never ends, and a switch waits
    // for the openings that have begun.
    _instance._starting.clear();
    _instance._activating = null;
  }

  static const _keyAccounts = kAccountRecordsPrefKey;
  static const _keyActive = 'active_account';

  List<Account> _accounts = [];
  int _activeIndex = 0;

  /// A soft session end (the core kept the account, the token is dead): the
  /// sign-in screen is shown for this account with its user id and homeserver
  /// prefilled. BCLogin reads it in initState and calls [takePendingReauth],
  /// which clears it so it applies once.
  ({String userId, String homeserver})? pendingReauth;

  /// Sets [pendingReauth] for [userId] (the signed-out account; the active one
  /// when null) from its record. Returns false when there is no such account.
  bool beginReauth([String? userId]) {
    Account? acc = userId == null
        ? null
        : _accounts.where((a) => a.userId == userId).firstOrNull;
    if (acc == null && userId == null) {
      acc = _activeIndex >= 0 && _activeIndex < _accounts.length
          ? _accounts[_activeIndex]
          : null;
    }
    if (acc == null) return false;
    pendingReauth = (userId: acc.userId, homeserver: acc.homeserver);
    return true;
  }

  /// Returns [pendingReauth] and clears it.
  ({String userId, String homeserver})? takePendingReauth() {
    final r = pendingReauth;
    pendingReauth = null;
    return r;
  }

  List<Account> get accounts => List.unmodifiable(_accounts);
  int get activeIndex => _activeIndex;

  /// Load the account registry (no backend init, cheap).
  ///
  /// [docsDir], when given, is the current data directory: a recorded store
  /// path that no longer exists is mapped onto it (see [rebaseDbPath]). It is
  /// passed in rather than resolved here so `load` never waits on a platform
  /// channel.
  Future<void> load({String? docsDir}) async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getStringList(_keyAccounts) ?? [];
    final accounts = <Account>[];
    for (final line in raw) {
      final parts = line.split(kAccountRecordSeparator);
      accounts.add(
        Account(
          userId: parts[0],
          homeserver: parts.length > 1 ? parts[1] : '',
          // A recorded path under a moved home directory is mapped onto the
          // current data directory (see rebaseDbPath).
          dbPath: parts.length > 2
              ? (docsDir == null ? parts[2] : rebaseDbPath(parts[2], docsDir))
              : await _dbFor(parts[0]),
        ),
      );
    }
    _accounts = accounts;
    _activeIndex = p.getInt(_keyActive) ?? 0;
    // REQ-AUTH-004/REQ-PUSH-008: re-register a UnifiedPush "instance" (named
    // after its own userId) for EVERY signed-in account on every app start,
    // not just the active one — see PushUseCase.registerAccountInstance's
    // own doc for why this is what actually lets a background account's
    // homeserver push at all once the whole process is later killed.
    // Deliberately not awaited: a slow/offline distributor round trip must
    // never delay first paint, same reasoning as
    // startBackgroundSyncForOtherAccounts below (main.dart's own call site).
    unawaited(_registerPushInstancesForAllAccounts());
    notifyListeners();
  }

  /// See [load]'s call site. Best-effort per account — one account's
  /// registration failing (e.g. that account's own distributor state is
  /// somehow broken) must never block another's.
  Future<void> _registerPushInstancesForAllAccounts() async {
    for (final account in List<Account>.of(_accounts)) {
      await AppState().push.registerAccountInstance(account.userId);
    }
  }

  // REQ-PLAT-008: secondary-account stores used to live under
  // Directory.systemTemp — the OS temp directory, which several distros
  // clear on every boot (systemd-tmpfiles' default "Age" rules for /tmp),
  // silently losing a secondary account's session/E2EE keys. The primary
  // account's db (see lib/main.dart's `getApplicationDocumentsDirectory()`
  // call) never had this problem; secondary accounts now use the same
  // durable directory. Cached after the first successful resolution so
  // `load()`'s per-line loop doesn't repeat the platform-channel round trip.
  static String? _docsDirPath;

  static Future<String> _dbFor(String userId) async {
    final base = _docsDirPath ??= await _resolveDocsDir();
    return '$base/barechat_${userId.hashCode.abs()}.db';
  }

  static Future<String> _resolveDocsDir() async {
    try {
      final dir = await AppDirs.documents();
      return dir.path;
    } catch (_) {
      // No path_provider platform channel available (e.g. some test
      // harnesses) — fall back to the old behavior rather than throwing,
      // since a working (if non-durable) db path beats none at all.
      return Directory.systemTemp.path;
    }
  }

  /// Test-only: clears the cached documents-directory path so tests don't
  /// leak a mocked value into each other.
  @visibleForTesting
  static void resetDocsDirCacheForTest() => _docsDirPath = null;

  /// REQ-AUTH-004/REQ-PUSH-008: userId of the account being displaced by an
  /// in-progress "Add account" login, set by [beginAddAccount] and consumed
  /// by [addAccount] — records who to hand off to a background session once
  /// the new account's login actually succeeds (mirrors what [switchTo]
  /// does for an existing-account switch).
  String? _pendingHandoffUserId;

  /// Live background sync sessions for signed-in accounts that are NOT the
  /// currently active one, keyed by userId — see [BackgroundAccountSession].
  final Map<String, BackgroundAccountSession> _background = {};

  /// Test-only visibility onto which accounts currently have a background
  /// session running, without exposing the sessions themselves.
  @visibleForTesting
  Set<String> get backgroundSessionUserIdsForTest => _background.keys.toSet();

  /// Test-only: the actual running [BackgroundAccountSession] for [userId],
  /// if any — lets a live-server test inspect its [SyncUseCase] directly
  /// (e.g. `.sync.rooms`, `.sync.messagingStyleFor(...)`) to confirm it
  /// really is independently syncing and building notifications, matching
  /// REQ-PUSH-008's own verify clause.
  @visibleForTesting
  BackgroundAccountSession? backgroundSessionForTest(String userId) =>
      _background[userId];

  /// REQ-AUTH-004/REQ-PUSH-008: call this BEFORE logging in for an
  /// ADDITIONAL account (i.e. when [accounts] is already non-empty — see
  /// login.dart's "Add account" flow, reached from user_settings.dart's
  /// "Add Account" button). Re-points the shared [BareChatBackend] singleton
  /// at a brand-new, never-before-used session store so the
  /// about-to-be-displaced account's own on-disk session (at its own
  /// already-registered dbPath) is never touched by the new login.
  ///
  /// The old design instead logged the new account in directly on top of
  /// the still-open previous account's handle/store and tried to *copy*
  /// the (by-then-overwritten) store into a fresh path afterward in
  /// [addAccount] — which silently never actually worked against the real
  /// backend (matrix-rust-sdk's sqlite_store is a whole directory, not a
  /// single file, so the old copy code's `FileSystemEntityType.file` guard
  /// was always false — see test/barechat/account_manager_test.dart's own
  /// "does not throw when the current db path is a directory" case, which
  /// only ever asserted "doesn't throw," never that anything was actually
  /// copied) and, on the rare occasion a plain-file store WAS in play (e.g.
  /// a test double), clobbered the displaced account's own registered
  /// store with the new account's session instead of preserving it.
  /// The core syncing [userId] behind the open account, if there is one.
  MatrixBackend? backgroundBackend(String userId) =>
      _background[userId]?.backend;

  Future<void> beginAddAccount() async {
    _pendingHandoffUserId = BareChatBackend().userId;
    await AppState().endLiveSessions();
    _keptFiles += await BareChatBackend().keepUnsentMedia();
    await BareChatBackend().init(dbPath: await _freshDbPath());
  }

  /// A guaranteed-not-yet-used session-store path under the app documents
  /// directory — distinct from [_dbFor]'s deterministic per-userId path
  /// since, at the point [beginAddAccount] needs one, the new account's
  /// userId isn't known yet (login/register haven't run).
  Future<String> _freshDbPath() async {
    final base = _docsDirPath ??= await _resolveDocsDir();
    return '$base/barechat_new_${DateTime.now().microsecondsSinceEpoch}.db';
  }

  /// Removes [db] from disk unless some account record actually points at it.
  ///
  /// matrix-rust-sdk's sqlite store is a whole DIRECTORY, not a file — so this
  /// handles both shapes, and [keep] guards the one case where the path IS
  /// still live: the singleton backend is currently opened on it (the
  /// displaced account's own store, or, for a very first login that is also a
  /// re-login, the app's primary store). Deleting a store the open backend
  /// handle still needs would be far worse than the stray directory this
  /// exists to remove, so a failure here is swallowed rather than allowed to
  /// break a successful login.
  Future<void> _discardStoreDir(String db, {required String keep}) async {
    if (db == keep) return;
    try {
      // The client of [db] closes in the background: deleting under it fails
      // on Windows and would leave the store, messages included, on disk.
      await RustSdkBackend.storeClosed(db);
      unawaited(BareChatBackend().forgetRecoveryKey(path: db));
      final type = FileSystemEntity.typeSync(db);
      if (type == FileSystemEntityType.directory) {
        Directory(db).deleteSync(recursive: true);
      } else if (type == FileSystemEntityType.file) {
        File(db).deleteSync();
      }
    } catch (_) {
      // Best-effort: an undeletable leftover is litter, not a broken login.
    }
  }

  /// Register an account after a successful login. The account's db is
  /// whatever store [BareChatBackend] is CURRENTLY (already) using — for
  /// the very first-ever login that's the app's primary db (main.dart's
  /// startup dbPath); for an additional account, [beginAddAccount] has
  /// already re-pointed the singleton at a fresh store before login ran, so
  /// it's that fresh path instead. See [beginAddAccount]'s doc comment for
  /// why this no longer copies a store into place after the fact.
  Future<void> addAccount({
    required String userId,
    required String homeserver,
  }) async {
    final handoffUserId = _pendingHandoffUserId;
    _pendingHandoffUserId = null;
    final db = BareChatBackend().dbPath ?? await _dbFor(userId);
    if (_accounts.any((a) => a.userId == userId)) {
      final existingIndex = _accounts.indexWhere((a) => a.userId == userId);
      final existing = _accounts[existingIndex];
      _activeIndex = existingIndex;
      // Re-login of an ALREADY-registered account (a soft-logged-out account
      // signing in again, or any known user id). The login that just ran wrote
      // its NEW session into [db], the store the singleton is open on
      // ([beginAddAccount] made it fresh). The record must ADOPT that store:
      // keeping the account on its old one meant the old, dead session.json
      // won again at the next start and the sign-in silently did nothing. The
      // old store's E2EE keys belong to a device that no longer exists (the
      // core makes a new device_id on every login), so nothing is lost by
      // dropping it. The same user signed in at a DIFFERENT homeserver
      // address also moves the record to that address.
      final oldDb = existing.dbPath;
      final adopt = db != oldDb;
      if (adopt ||
          (homeserver.isNotEmpty && homeserver != existing.homeserver)) {
        _accounts[existingIndex] = Account(
          userId: existing.userId,
          homeserver: homeserver.isNotEmpty ? homeserver : existing.homeserver,
          dbPath: db,
        );
      }
      await _persist();
      if (adopt) {
        // A background session of this account may hold the old store open.
        await _stopBackgroundSession(userId);
        // Never delete a store another record (or the open backend) uses.
        // What waits to be sent goes to the new store first; kept when it
        // cannot.
        if (!_accounts.any((a) => a.dbPath == oldDb) &&
            await AccountRecords.carry(oldDb, db)) {
          await _discardStoreDir(oldDb, keep: db);
        }
        // The account this login displaced (a different user) keeps syncing
        // in the background, as for a brand-new additional account.
        if (handoffUserId != null && handoffUserId != userId) {
          unawaited(startBackgroundSessionAfterFirstSync(handoffUserId));
        }
      }
      // Post-login (see login.dart's _completeAuthSuccess, bounded by
      // _runBestEffort): never let cleanup turn a successful sign-in into a
      // reported failure.
      try {
        unawaited(AppState().calls.init());
        unawaited(AppState().push.registerAccountInstance(userId));
      } catch (_) {}
      notifyListeners();
      return;
    }

    _accounts.add(Account(userId: userId, homeserver: homeserver, dbPath: db));
    _activeIndex = _accounts.length - 1;
    await _persist();
    // REQ-AUTH-004/REQ-PUSH-008: the account this new login just displaced
    // (if any) keeps syncing/notifying in the background instead of going
    // dark — mirrors [switchTo]'s handoff below.
    if (handoffUserId != null && handoffUserId != userId) {
      unawaited(startBackgroundSessionAfterFirstSync(handoffUserId));
    }
    // REQ-AUTH-004/REQ-PUSH-008: give this brand-new account its own
    // UnifiedPush instance right away too — see [load]'s matching call for
    // why this can't just wait for the next cold start (this account is
    // signed in NOW, and could be killed-and-pushed-to before that happens).
    unawaited(AppState().push.registerAccountInstance(userId));
    notifyListeners();
  }

  /// Switch the active/foreground account: hand the currently-active
  /// account off to a background sync session (REQ-AUTH-004/REQ-PUSH-008 —
  /// it keeps syncing/notifying instead of going dark), then re-init the
  /// single foreground [BareChatBackend] with the target account's own
  /// store (session restored by the SDK) and start its sync. If the target
  /// account already had its own background session running (from a
  /// previous switch, or from app startup — see
  /// [startBackgroundSyncForOtherAccounts]), that session is stopped first:
  /// a store must never be opened by two live client handles at once.
  Future<void> switchTo(int index, {BareChatBackend? backend}) async {
    if (index < 0 || index >= _accounts.length) return;
    final target = _accounts[index];
    final oldUserId = BareChatBackend().userId;
    final b = backend ?? BareChatBackend();
    // The switch as the user feels it, on a live app's performance trace.
    PerfTrace.event('account_switch_begin');
    final stall = PerfTrace.watchStall('account_switch');
    final watch = Stopwatch()..start();
    Object? failure;
    try {
      if (oldUserId != target.userId) {
        await AppState().endLiveSessions();
        _keptFiles += await b.keepUnsentMedia();
      }
      _activating = target.userId;
      await _stopBackgroundSession(target.userId);
      _activeIndex = index;
      await _persist();
      await b.init(dbPath: target.dbPath);
      // REQ-CALL-002: initialize the call engine for the new account. See
      // AppState.init()'s matching call for the normal-startup case.
      unawaited(AppState().calls.init());
      if (b.isLoggedIn) await b.startSync();
      _activating = null;
      if (oldUserId != null && oldUserId != target.userId) {
        unawaited(_startBackgroundSessionForUserId(oldUserId));
      }
    } catch (e) {
      failure = e.runtimeType;
      rethrow;
    } finally {
      _activating = null;
      PerfTrace.event(
        'account_switch_end',
        ms: watch.elapsedMilliseconds,
        error: failure,
      );
      // Previews are still being read after the switch returns.
      stall(const Duration(seconds: 3));
    }
    notifyListeners();
  }

  Future<void> removeAccount(int index) async {
    if (index < 0 || index >= _accounts.length) return;
    final removed = _accounts.removeAt(index);
    AccountDrafts.forget(removed.userId);
    forgetUnsentReplies(removed.userId);
    AppState().scheduledSend.forgetAccount(removed.userId);
    if (!_accounts.any((a) => a.dbPath == removed.dbPath)) {
      await AccountRecords.erase(removed.dbPath);
    }
    await _stopBackgroundSession(removed.userId);
    // REQ-AUTH-004/REQ-PUSH-008: undo [load]/[addAccount]'s instance
    // registration for the account that's no longer signed in — best-effort,
    // never blocks removal on it.
    unawaited(AppState().push.unregisterAccountInstance(removed.userId));
    unawaited(BareChatBackend().forgetRecoveryKey(path: removed.dbPath));
    if (_activeIndex >= _accounts.length) _activeIndex = _accounts.length - 1;
    await _persist();
    notifyListeners();
  }

  /// REQ-AUTH-004/REQ-PUSH-008: called once at app startup, after [load] —
  /// the singleton [BareChatBackend] has already restored ONE account's
  /// session (whichever db main.dart pointed it at); this starts a
  /// background sync session for every OTHER registered account, so a cold
  /// start resumes multi-account syncing exactly like an in-session
  /// [switchTo] does, rather than leaving every account but the first dark
  /// until the user manually switches to each one.
  /// Asked again on every return to the app: a device that was locked gives
  /// the store key only now, and a session already running is left alone.
  AppLifecycleListener? _onReturn;

  Future<void> startBackgroundSyncForOtherAccounts() async {
    _onReturn ??= AppLifecycleListener(
      onResume: () => unawaited(startBackgroundSyncForOtherAccounts()),
    );
    final activeUserId = BareChatBackend().userId;
    for (final account in List<Account>.of(_accounts)) {
      if (account.userId == activeUserId) continue;
      await _startBackgroundSessionForUserId(account.userId);
    }
  }

  /// REQ-AUTH-004/REQ-PUSH-008: wakes ONE specific account's own sync loop
  /// in response to a killed-process push that named it by UnifiedPush
  /// instance (= its userId) — see PushUseCase.routeMessageForInstance's own
  /// doc. Wired to [PushUseCase.wakeBackgroundAccountForPush] by
  /// [AppState.push]'s getter (kept out of push_usecase.dart as a direct
  /// import so that file's tests can drive the routing decision with a fake
  /// instead of this class's real SharedPreferences/FFI-backed sessions).
  ///
  /// A no-op for the currently-active account — its own live [SyncUseCase]
  /// already owns waking on a push (see PushUseCase.wakeSyncForPush), this
  /// is only for accounts NOT currently in the foreground. Reuses
  /// [_startBackgroundSessionForUserId] (which itself reuses
  /// [BackgroundAccountSession.start]) so a push arriving for an account
  /// that already has a live background session running — e.g. this same
  /// cold start's own [startBackgroundSyncForOtherAccounts] fan-out already
  /// got to it first — is a safe, cheap no-op here (that session is already
  /// polling on its own short interval); otherwise this is what starts that
  /// account's sync for the very first time in this process, directly and
  /// without waiting on every other account's own turn in that fan-out's
  /// sequential loop.
  Future<void> wakeBackgroundAccountForPush(String userId) async {
    // BareChatBackend().userId (like .isLoggedIn/.homeserver) delegates to an
    // internal `late final` field only assigned inside .init() — checking
    // isInitialized first avoids a LateInitializationError before any
    // session has ever been restored (e.g. the very first push arriving in a
    // freshly-killed process, before main()'s own AppState().init() call has
    // finished — see main.dart's startup sequence).
    if (BareChatBackend().isInitialized && userId == BareChatBackend().userId)
      return;
    await _startBackgroundSessionForUserId(userId);
  }

  /// REQ-AUTH-004/REQ-PUSH-008: send one pusher request on behalf of
  /// [userId] when a fresh UnifiedPush endpoint arrives for an account other
  /// than the currently-active one — wired to
  /// [PushUseCase.sendPusherForAccount] by [AppState.push]'s getter (see
  /// [wakeBackgroundAccountForPush]'s doc for why this is injected rather
  /// than imported directly).
  ///
  /// Reuses a live [BackgroundAccountSession]'s own backend if [userId]
  /// already has one running — never opens a second competing handle onto
  /// the same on-disk store (see that class's own safety invariant);
  /// otherwise opens a throwaway [RustSdkBackend] against that account's own
  /// dbPath just long enough to send the request, and disposes it again
  /// either way. Returns null for any userId not known locally (never added,
  /// or removed since) or with no valid session left to restore.
  Future<Map<String, dynamic>?> setPusherForAccount(
    String userId,
    Map<String, dynamic> request,
  ) async {
    final account = _findByUserId(userId);
    if (account == null) return null;
    await _starting[userId];
    final live = _background[userId]?.backend;
    RustSdkBackend? throwaway;
    if (live == null) {
      throwaway = (await openStoredAccount(account.dbPath)).$2;
      if (throwaway == null) return null;
    }
    try {
      return await (live ?? throwaway!).setPusher(request);
    } finally {
      throwaway?.dispose();
    }
  }

  Account? _findByUserId(String userId) {
    for (final a in _accounts) {
      if (a.userId == userId) return a;
    }
    return null;
  }

  /// Hand-off for [addAccount]: opening the displaced account's store is a
  /// synchronous native call on the UI isolate (BackgroundAccountSession.start
  /// -> backend.init -> barechat_init), so doing it while the new account is
  /// still logging in stalls that login whenever the old account's server is
  /// unreachable. Wait for the new account's first sync (bounded) and only
  /// then open the old store; the old account loses at most that long of
  /// background sync.
  @visibleForTesting
  Future<void> startBackgroundSessionAfterFirstSync(String userId) async {
    try {
      await firstSyncWaiter().timeout(const Duration(seconds: 20));
    } catch (_) {
      // No first sync in time: start anyway, as before.
    }
    await _startBackgroundSessionForUserId(userId);
  }

  /// Completes when the active account's first sync is done (immediately if
  /// it already is). A field so a test can control when that happens.
  @visibleForTesting
  static Future<void> Function() firstSyncWaiter = () async {
    final backend = BareChatBackend();
    if (!backend.hasSynced) await backend.onSync.first;
  };

  /// How a displaced/other account's background session is opened. A field so
  /// a test can stand in a slow or hung old client without a live server.
  @visibleForTesting
  static Future<BackgroundAccountSession?> Function({
    required String userId,
    required String homeserver,
    required String dbPath,
  })
  backgroundSessionStarter = BackgroundAccountSession.start;

  Future<void> _startBackgroundSessionForUserId(String userId) async {
    if (_background.containsKey(userId)) return; // already running
    if (_starting.containsKey(userId)) return; // being opened
    if (userId == _activating) return; // the app itself is opening it
    final account = _findByUserId(userId);
    if (account == null) return; // logged out/removed meanwhile
    // Safety net: never open the same store the active singleton is
    // currently using (see BackgroundAccountSession's own doc comment).
    if (account.dbPath == BareChatBackend().dbPath) return;
    final opened = Completer<void>();
    _starting[userId] = opened.future;
    BackgroundAccountSession? session;
    try {
      session = await backgroundSessionStarter(
        userId: account.userId,
        homeserver: account.homeserver,
        dbPath: account.dbPath,
      );
      if (session != null) _background[userId] = session;
    } finally {
      _starting.remove(userId);
      opened.complete();
    }
  }

  /// Accounts whose background session is being opened, each with the end of
  /// that opening: until then the store is in use, though no session of it is
  /// in [_background] yet.
  final Map<String, Future<void>> _starting = {};

  /// The account a switch is opening as the active one.
  String? _activating;

  int _keptFiles = 0;

  /// Files kept unsent by the switches since this was last asked, to be told.
  int takeKeptFiles() {
    final n = _keptFiles;
    _keptFiles = 0;
    return n;
  }

  Future<void> _stopBackgroundSession(String userId) async {
    await _starting[userId];
    final session = _background.remove(userId);
    session?.dispose();
  }

  /// Tears down every running background session and forgets them. This is
  /// the desktop exit-lifecycle's share of the teardown (see
  /// lib/barechat/features/desktop_exit.dart): each session owns its own
  /// native client, and a leaked one keeps the process alive after the
  /// window is gone.
  void disposeBackgroundSessions() {
    for (final session in _background.values) {
      session.dispose();
    }
    _background.clear();
  }

  /// Test-only: same teardown, kept as its own name so a test that started
  /// real ones (against the real .so) doesn't leak native handles into the
  /// next test in the same process.
  @visibleForTesting
  void disposeBackgroundSessionsForTest() {
    disposeBackgroundSessions();
  }

  /// REQ-AUTH-006: remove the account matching [userId], if one is
  /// registered — the lookup logout needs (it only has the just-logged-out
  /// user's id, not their index) factored out so both logout call sites
  /// (lib/barechat/ui/user_settings.dart, lib/barechat/ui/chat_list.dart)
  /// share one implementation instead of duplicating the same
  /// `indexWhere`. A no-op if no matching account is registered (e.g. the
  /// session was never added via [addAccount] in the first place).
  Future<void> removeAccountByUserId(String userId) async {
    final idx = _accounts.indexWhere((a) => a.userId == userId);
    if (idx != -1) await removeAccount(idx);
  }

  Future<void> _persist() async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(
      _keyAccounts,
      _accounts
          .map(
            (a) => encodeAccountRecord(
              userId: a.userId,
              homeserver: a.homeserver,
              dbPath: a.dbPath,
            ),
          )
          .toList(),
    );
    await p.setInt(_keyActive, _activeIndex);
  }
}

// START_STARTUP_DB_PATH
/// purpose: Choose which account's database the app opens at startup.
// END_STARTUP_DB_PATH

/// purpose: Pick the db the app must open at startup: the persisted active
/// account's own store (the first account is `barechat.db`, an added one its
/// `barechat_new_<ts>.db`), reusing [resolveBackgroundDbPath]'s prefs
/// mapping. If that store is missing on disk, logs it and falls back to
/// `barechat.db` instead of failing.
Future<String> resolveStartupDbPath(String docsDirPath) async {
  final primary = '$docsDirPath/barechat.db';
  final chosen = await resolveBackgroundDbPath(docsDirPath);
  if (chosen == primary) return primary;
  if (FileSystemEntity.typeSync(chosen) == FileSystemEntityType.notFound) {
    debugPrint(
      'AccountManager: active account store $chosen missing, '
      'falling back to $primary',
    );
    restoreLog(restoreActiveStoreMissingLine(chosen, primary));
    return primary;
  }
  return chosen;
}
