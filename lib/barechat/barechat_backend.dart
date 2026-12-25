// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_BARECHAT_BACKEND
/// purpose: Facade over domain use cases + backend. Singleton ChangeNotifier.
///   Coordinates init → auth → sync → room operations.
///   UI code calls this; logic lives in domain/.
/// intent: Single point of DI for the entire app. Reduces coupling: UI never
///   calls RustSdkBackend directly.
/// END_BARECHAT_BACKEND

import 'dart:async';
import 'package:barechat/barechat/app/outgoing_files.dart';
import 'package:barechat/barechat/domain/keeps_media.dart';
import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/session_backend.g.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/account_record.dart';
import 'package:barechat/barechat/app/restore_log.dart';
import 'package:barechat/barechat/app/recovery_key_keeper.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/backend/room_core_order.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/diag_trace.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/outgoing_preview.dart';
import 'package:barechat/barechat/features/media_autosave.dart';
import 'package:barechat/barechat/domain/sends_once.dart';
import 'package:barechat/barechat/domain/sync_core_state.dart';
import 'package:barechat/barechat/domain/auth_usecase.dart';
import 'package:barechat/barechat/domain/core_log_source.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_usecase.dart';
import 'package:barechat/barechat/domain/space_usecase.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/features/conversation_shortcuts.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Resolves an `mxc://` URL to an https download URL. Shared by
/// [BareChatBackend.resolveMxc] (the active account) and
/// [BackgroundAccountSession] (REQ-AUTH-004/REQ-PUSH-008's per-account
/// background sync sessions, see lib/barechat/app/background_account_session.dart)
/// so both resolve avatars/media the same way without duplicating the
/// parsing logic. [homeserver] is the account's own homeserver (falls back
/// to deriving one from [userId]'s server-name part when null/empty, e.g.
/// for a restored session that never went through an explicit login() call
/// this process — see AuthUseCase.homeserver's doc comment for why that
/// can be null even for a genuinely logged-in account).
/// REQ-MEDIA-039/041: uses the authenticated media endpoint
/// (the client v1 media download route, Matrix spec v1.11+) rather
/// than the legacy unauthenticated media v3 download route this
/// used to build. Confirmed live against this project's own test
/// homeserver (Synapse 1.157.2, default config): the legacy path 404s
/// outright ("M_NOT_FOUND") the moment authenticated media is enabled —
/// which newer Synapse defaults to — so every plain (non-encrypted) image/
/// avatar/file in the app silently failed to load ("Image failed to load")
/// against any such server, never just a slow-network hiccup. The
/// authenticated endpoint requires a bearer token on every request; see
/// [BareChatBackend.mediaAuthHeaders], threaded into `Image.network`/
/// `NetworkImage` wherever a `resolveMxc`-produced URL is actually
/// rendered (BCMediaImage, BCAvatar).
String resolveMxcUrl(
  String mxcUrl, {
  required String? homeserver,
  required String? userId,
}) {
  if (!mxcUrl.startsWith('mxc://')) return mxcUrl;
  final parts = mxcUrl.replaceFirst('mxc://', '').split('/');
  if (parts.length < 2) return mxcUrl;
  final hs = (homeserver != null && homeserver.isNotEmpty)
      ? homeserver
      : 'https://${userId?.split(':').last ?? 'matrix.org'}';
  final base = hs.endsWith('/') ? hs.substring(0, hs.length - 1) : hs;
  return '$base/_matrix/client/v1/media/download/${parts[0]}/${parts[1]}';
}

class BareChatBackend extends ChangeNotifier {
  static final BareChatBackend _instance = BareChatBackend._();
  factory BareChatBackend() => _instance;
  BareChatBackend._();

  MatrixBackend? _backend;
  String? _dbPath;
  late SyncUseCase _sync;
  /// Null until [init] assigns it. It was `late`, so every read before the
  /// first init() threw `LateInitializationError`: the root redirect reads
  /// `isLoggedIn` to pick the rooms or the login route and the throw left
  /// `main()` before the first frame. Nullable so "no backend yet" reads as a
  /// plain false/null; the calls below keep `!` because nothing can log in
  /// before init() has run.
  AuthUseCase? _auth;
  late RoomUseCase _room;

  /// Counts the cores released: a screen's handle ([screen]) is good while
  /// this stands where it was when the screen was opened.
  int _sessionNumber = 0;
  int get session => _sessionNumber;

  /// The handle a screen or widget holds, taken when it is opened and before
  /// anything is awaited: once the account it was opened under is left, what
  /// it asks for fails instead of running as the next one.
  static BareChatBackend screen() => SessionBackend(_instance);

  /// Whether [_room] belongs to the live core. False from the release of a
  /// session (account switch, sign-out) until the next one is bound: an action
  /// taken on a screen of the leaving account must not reach the released core.
  bool _roomLive = false;
  RoomUseCase get _liveRoom =>
      _roomLive ? _room : (throw const SessionClosedError());
  late SpaceUseCase _space;

  /// Whether [init] has assigned [_sync] yet. See [_syncOrNull].
  bool _hasSynced = false;
  static bool _testMode = false;
  static MatrixBackend? _testBackend;

  /// The client [init] makes; replaced by tests that start from a process
  /// where nothing has started yet (an injected one comes with its sync).
  @visibleForTesting
  static MatrixBackend Function() newBackend = RustSdkBackend.new;

  /// Test-only: inject a mock backend. Resets singleton state.
  @visibleForTesting
  static void injectTestBackend(MatrixBackend mock) {
    _instance._backend = mock;
    OutgoingFiles.clear();
    _instance._resetUploadLimit();
    _testBackend = mock;
    _instance._dbPath = null;
    // Initialize use cases with the mock backend
    _instance._sync = SyncUseCase(
      mock,
      onNotificationResponse: null,
    );
    _instance._forwardSessionEnded();
    _instance._forwardSync();
    _instance._auth = AuthUseCase(mock);
    _instance._hasSynced = true;
    _instance._room = RoomUseCase(mock);
    _instance._roomLive = true;
    _instance._space = SpaceUseCase(mock);
  }

  /// Test-only: restore default (real) backend state.
  ///
  /// Also stops any sync loop [injectTestBackend] (or a test calling
  /// [startSync] directly) may have started, so a `testWidgets` test's
  /// fake-async zone does not fail on pending work left behind. Safe to call
  /// even when no sync was ever started.
  @visibleForTesting
  static void resetBackend() {
    // [_sync] and [_auth] are assigned by [init]; stopping a sync that never
    // started is a no-op, so a reset on a fresh singleton must not throw.
    _instance._syncOrNull?.stop();
    _instance._roomLive = false;
    _instance._backend = null;
    OutgoingFiles.clear();
    _instance._resetUploadLimit();
    _instance._auth = null;
    _instance._hasSynced = false;
    _instance._storeOpening = null;
    _instance.openSignedOutStoreBeside = false;
    _testBackend = null;
  }

  /// [_sync], or null when [init] has not run yet (`_sync` is `late` and would
  /// throw on an early read).
  SyncUseCase? get _syncOrNull => _hasSynced ? _sync : null;

  /// REQ-PLAT-034: the app's one real local-notification response handler
  /// (Reply/Mark-as-read quick actions + taps) — set once by
  /// `PushUseCase.init()` (lib/barechat/app/push_usecase.dart) the first
  /// time the room list mounts, and never cleared afterward. Kept here
  /// rather than as a field on [SyncUseCase] itself because this object is
  /// a singleton that outlives every [SyncUseCase] it constructs, whereas
  /// [_sync] is replaced on every [init] call (including account
  /// switches via `AccountManager.switchTo`) — without this, a fresh
  /// `SyncUseCase` built by a later [init] call would have no way to know
  /// about the real handler `PushUseCase.init()` already registered
  /// earlier in the process. See [SyncUseCase.initNotifications]'s doc
  /// comment for the exact reachable bug this fixes (account switching
  /// used to silently null out the reply/mark-read callback).
  void Function(NotificationResponse)? notificationResponseHandler;

  /// purpose: Core log lines newer than [afterSeq] for the debug overlay;
  ///   empty when the backend cannot provide them.
  List<CoreLogLine> pollCoreLog(int afterSeq) {
    final b = _backend;
    return b is RustSdkBackend ? b.pollCoreLog(afterSeq) : const [];
  }

  MatrixBackend get backend => _backend!;
  bool get isAvailable =>
      _backend is RustSdkBackend && (_backend as RustSdkBackend).isAvailable;
  bool get isInitialized => _backend != null;
  bool get isLoggedIn => _auth?.isLoggedIn ?? false;
  String? get userId => _auth?.userId;
  String? get homeserver => _auth?.homeserver;

  /// Path to the SQLite store backing the current session (for account switch).
  String? get dbPath => _dbPath;

  /// Sync results of the current account. Stable across [init] (which
  /// replaces [_sync]): a screen that outlives an account switch keeps
  /// hearing the new account.
  Stream<BCSyncResult> get onSync => _syncResults.stream;

  /// Whether a sync result has already arrived in this session.
  bool get hasSynced => _sync.hasSynced;

  /// Whether the latest sync poll failed (see [SyncUseCase.pollFailing]).
  bool get syncFailing => _sync.pollFailing;

  /// REQ-MEDIA-067: the per-room incoming-media auto-save.
  MediaAutoSave get mediaAutoSave => _sync.mediaAutoSave;
  Stream<String> get onSyncError => _syncErrors.stream;

  // START_FORWARD_SYNC
  // Synchronous controllers: forwarding adds no turn between a use case's
  // event and its listeners.
  final _syncResults = StreamController<BCSyncResult>.broadcast(sync: true);
  final _syncErrors = StreamController<String>.broadcast(sync: true);
  final _callSignals = StreamController<BCCallSignal>.broadcast(sync: true);
  final List<StreamSubscription<Object?>> _syncForwards = [];

  /// purpose: Move the stable streams ([onSync], [onSyncError],
  /// [onCallSignal]) to the current [_sync].
  /// input: none (reads [_sync]).
  /// output: none.
  /// sideEffects: cancels the previous use case's subscriptions.
  void _forwardSync() {
    for (final sub in _syncForwards) {
      sub.cancel();
    }
    _syncForwards
      ..clear()
      ..add(_sync.onSync.listen(_syncResults.add))
      ..add(_sync.onSyncError.listen(_syncErrors.add))
      ..add(_sync.onCallSignal.listen(_callSignals.add));
  }
  // END_FORWARD_SYNC

  /// REQ-AUTH-013 (hard logout, no requirement of its own): the server ended the session for good. Stable across
  /// [init] (which replaces [_sync]): each new SyncUseCase is forwarded here.
  Stream<BCSessionEnd> get onSessionEnded => _sessionEndedController.stream;
  final _sessionEndedController = StreamController<BCSessionEnd>.broadcast();
  StreamSubscription<BCSessionEnd>? _sessionEndedSub;
  void _forwardSessionEnded() {
    _sessionEndedSub?.cancel();
    _sessionEndedSub = _sync.onSessionEnded.listen((end) {
      restoreLog(restoreTokenRefusedLine);
      _sessionEndedController.add(end);
    });
  }

  /// REQ-CALL-002/003: real Matrix VoIP call-signaling events
  /// (m.call.invite/answer/candidates/hangup/reject) surfaced from the sync
  /// loop, for [CallUseCase] to drive incoming-call detection and active
  /// in-call SDP/ICE exchange.
  Stream<BCCallSignal> get onCallSignal => _callSignals.stream;

  List<BCRoom> get rooms => _sync.rooms;

  /// [rooms] in the order the core's chat list gives (see
  /// [orderRoomsByCore]): what a picker listing rooms shows.
  List<BCRoom> get roomsInCoreOrder => _inCoreOrder(rooms);

  /// The joined rooms of [rooms] in core order (see
  /// [joinedRoomsInCoreOrder]): what a picker that posts into a room shows.
  List<BCRoom> get roomsToPostInCoreOrder => joinedRoomsInCoreOrder(
    rooms,
    ownUser: userId ?? '',
    live: _liveCore,
  );

  /// The spaces of [list] nobody lists as a child, in the core's order.
  List<BCRoom> topLevelSpacesOf(List<BCRoom> list) =>
      topLevelSpacesByCore(list, ownUser: userId ?? '', live: _liveCore);

  RustSdkBackend? get _liveCore {
    final Object? b = _backend;
    return b is RustSdkBackend && b.isAvailable && isLoggedIn && userId != null
        ? b
        : null;
  }

  List<BCRoom> _inCoreOrder(List<BCRoom> list) =>
      orderRoomsByCore(list, ownUser: userId ?? '', live: _liveCore);

  /// The merged room store, exposed so tests can seed it like a sync tick.
  @visibleForTesting
  RoomStore get syncStoreForTest => _sync.store;

  /// Resolve the at-rest key for [dbPath] and decide how to open it.
  ///
  /// Returns the key to pass to the backend, or null to open unencrypted.
  /// Three cases, and the third is the one that needs judgement:
  ///
  ///   * nothing on disk → create the store encrypted under a fresh key.
  ///   * already encrypted → use its key. If the key is GONE from secure
  ///     storage (uninstall that cleared the keychain but left the data, a
  ///     restored backup that carried files but not secrets) the store is
  ///     unreadable; we say so instead of generating a new key, which would
  ///     produce a store that simply cannot be opened.
  ///   * present but unencrypted → a store from a build older than at-rest
  ///     encryption. It CANNOT be encrypted in place (matrix-sdk would mint a
  ///     new store cipher and then hash/encrypt around the rows already
  ///     there). Encrypting it therefore means discarding it, which costs the
  ///     local message cache AND this device's crypto identity — every
  ///     encrypted room stops decrypting until keys arrive from backup or a
  ///     re-verification. That is a user's call, not something to do silently
  ///     on their behalf, so this keeps using it as-is and logs it. New
  ///     installs — i.e. everyone, since no public release has shipped — get
  ///     encryption from the start.
  Future<String?> _resolveStoreKey(String dbPath) async {
    diagTrace('B1a storeState call');
    final state = await _backend!.storeState(dbPath);
    diagTrace('B1b storeState needsMigration=${state.needsMigration} encrypted=${state.encrypted}');

    if (state.needsMigration) {
      debugPrint(
        'BareChat: the store at $dbPath predates at-rest encryption and is '
        'being opened unencrypted. It cannot be upgraded in place; migrating '
        'means discarding the local cache and this device\'s crypto identity.',
      );
      return null;
    }

    if (state.encrypted) {
      // No catch here, deliberately. If the platform secure storage is
      // unreachable we genuinely cannot open this store, and falling back to
      // "open it unencrypted" would not work either (matrix-sdk needs the
      // cipher) — so an error the caller can show beats a confusing failure
      // deeper in the SDK.
      final String? existing;
      try {
        // Same budget as the fresh-store path: a credential store that never
        // answers must end in a named reason, not in the generic 90 s ceiling.
        existing = await _storeKeys.existing(dbPath, budget: storeKeyTimeout);
      } on StoreKeyUnavailableException catch (e) {
        restoreLog(restoreStoreKeyUnavailableLine(dbPath, e.cause ?? e));
        rethrow;
      }
      if (existing == null) {
        restoreLog(restoreStoreKeyAbsentLine(dbPath));
        throw StateError(
          'The store at $dbPath is encrypted but its key is missing from '
          'secure storage, so it cannot be opened. The store has to be '
          'discarded and the account signed in again.',
        );
      }
      return existing;
    }

    // Fresh store. Only a Linux session with no keyring at all may fall back
    // to an unencrypted store; a slow or failing keystore never may.
    try {
      return await _obtainStoreKey(dbPath);
    } on StoreKeyUnavailableException catch (e) {
      restoreLog(restoreStoreKeyUnavailableLine(dbPath, e.cause ?? e));
      if (linuxWithoutSessionBus && !e.timedOut) {
        debugPrint(
          'BareChat: no DBUS session bus on Linux and secure storage is '
          'unavailable (${e.cause.runtimeType}); creating the store UNENCRYPTED.',
        );
        return null;
      }
      rethrow;
    }
  }

  /// The key for a new store, within the [storeKeyTimeout] budget.
  Future<String> _obtainStoreKey(String dbPath) async {
    final b = _backend;
    final rand = b is RustSdkBackend ? b.randomBytesBase64 : null;
    try {
      final k = await _storeKeys.obtain(
        dbPath,
        randomB64: rand,
        budget: storeKeyTimeout,
      );
      diagTrace('B1c keychain key obtained');
      return k;
    } on StoreKeyUnavailableException catch (e) {
      diagTrace('B1c keychain ${e.timedOut ? 'TIMEOUT' : 'ERROR'} ${e.cause}');
      rethrow;
    }
  }

  /// Overridable so tests can supply a fake secure storage without reaching
  /// for a platform channel that does not exist in the test sandbox.
  @visibleForTesting
  StoreKeyService storeKeys = StoreKeyService();

  /// Total budget for obtaining the store key. First use of the Android
  /// keystore can take well over 5s; tests may set a short value.
  @visibleForTesting
  Duration storeKeyTimeout = kStoreKeyBudget;

  StoreKeyService get _storeKeys => storeKeys;

  /// The recovery key the user has not confirmed as saved, per account.
  @visibleForTesting
  RecoveryKeyKeeper recoveryKeys = RecoveryKeyKeeper();

  /// Keeps a newly created [key] for the account at [path] (the current one
  /// when not given). False when there is no secure storage to take it.
  Future<bool> keepRecoveryKey(String key, {String? path}) =>
      recoveryKeys.keep(path ?? _dbPath ?? '', key);

  Future<String?> unsavedRecoveryKey() =>
      recoveryKeys.unsaved(_dbPath ?? '');

  Future<bool> forgetRecoveryKey({String? path}) =>
      recoveryKeys.forget(path ?? _dbPath ?? '');

  static void enableTestMode() {
    _testMode = true;
  }

  static void disableTestMode() {
    _testMode = false;
  }

  /// Set by start-up before the first [init]: with no session on disk, [init]
  /// returns without waiting for the store (secure storage can take tens of
  /// seconds on a first launch), so the sign-in form shows at once. Used up by
  /// that call.
  bool openSignedOutStoreBeside = false;

  Future<void>? _storeOpening;

  /// Completes when a store that [init] left opening is open; fails as that
  /// opening failed. Completed already when nothing was left behind.
  Future<void> get storeReady => _storeOpening ?? Future<void>.value();

  /// [call], after a store still opening beside the sign-in form is open.
  Future<T> _onStore<T>(Future<T> Function() call) {
    final opening = _storeOpening;
    return opening == null ? call() : opening.then((_) => call());
  }

  Future<void> init({String? dbPath}) async {
    // Never dispose or reopen under an opening still in flight. The old session
    // is closed before that wait; with nothing opening there is no wait at all:
    // an action taken right after this call must not reach the old core.
    final stillOpening = _storeOpening;
    if (stillOpening != null) {
      _roomLive = false;
      _sessionNumber++;
      try {
        await stillOpening;
      } catch (_) {
        // Reported by whoever waited on [storeReady].
      }
      _storeOpening = null;
    }
    if (_backend != null) {
      _roomLive = false;
      _sessionNumber++;
      _forgetSessionMedia();
      _syncOrNull?.stop();
      _backend?.dispose();
    }
    _dbPath = dbPath;
    if (!_testMode) {
      _backend = newBackend();
    } else if (_backend == null && _testBackend != null) {
      _backend = _testBackend;
    }
    final b = _backend;
    if (b is RustSdkBackend) {
      // REQ-E2EE-014: agent session ids use the core CSPRNG.
      AgentStore.randomB64Source = b.randomBytesBase64;
    }
    // An ephemeral (no dbPath) client has nothing on disk to protect, so
    // there is no key to resolve — tests rely on this path.
    final restoring = dbPath != null && dbPath.isNotEmpty;
    String? sessionFileFailure;
    if (restoring) {
      sessionFileFailure = sessionFileFailureLine(dbPath);
      if (sessionFileFailure != null) restoreLog(sessionFileFailure);
    }
    final beside =
        openSignedOutStoreBeside &&
        restoring &&
        !File('$dbPath${Platform.pathSeparator}session.json').existsSync();
    openSignedOutStoreBeside = false;
    if (beside) {
      _storeOpening = _openStore(dbPath, restoring).then((_) {
        _storeOpening = null;
        // The core's own word on why there is no session.
        _mirrorCoreRestoreLines();
      })..ignore();
    } else {
      await _openStore(dbPath, restoring);
    }
    // resolveMxc is a tear-off of the method below; it's fine that `_auth`
    // (which it reads) isn't assigned yet — by the time SyncUseCase actually
    // calls it (during a poll, well after init() returns), it will be.
    // REQ-PLAT-034: always pass whatever the current real
    // notificationResponseHandler is (null until PushUseCase.init() has
    // run once, the real handler forever after) — never omit it outright,
    // which is what let a later account switch silently overwrite an
    // already-registered real callback with null. See
    // [notificationResponseHandler]'s and
    // [SyncUseCase.initNotifications]'s doc comments.
    _sync = SyncUseCase(
      _backend!,
      onNotificationResponse: notificationResponseHandler,
    );
    _hasSynced = true;
    diagTrace('B4 SyncUseCase built');
    _forwardSessionEnded();
    _forwardSync();
    _auth = AuthUseCase(_backend!);
    if (restoring && !beside) {
      if (_auth!.isLoggedIn) {
        restoreLog(restoreOkLine);
        _logFirstSyncFailureOnce();
      } else {
        if (sessionFileFailure == null) {
          restoreLog(restoreClientBuildFailedLine(dbPath));
        }
        // The core's own reason (store locked, client restore refused, ...)
        // is only in its stderr/ring, which nobody reads on Windows.
        _mirrorCoreRestoreLines();
      }
    }
    if (!_testMode) {
      await _restoreHomeserverForRestoredSession(dbPath);
    }
    diagTrace('B5 homeserver restore done');
    _room = RoomUseCase(_backend!);
    _roomLive = true;
    _space = SpaceUseCase(_backend!);
    diagTrace('B6 before initNotifications');
    await _sync.initNotifications();
    diagTrace('B7 initNotifications done');
    _sync.onSync.listen((_) => notifyListeners());
  }

  /// The slow part of [init]: the store key from secure storage, then the
  /// native open.
  Future<void> _openStore(String? dbPath, bool restoring) async {
    diagTrace('B1 resolve store key');
    final String? storeKey;
    try {
      storeKey = (dbPath != null && dbPath.isNotEmpty)
          ? await _resolveStoreKey(dbPath)
          : null;
    } catch (e) {
      // The specific reason (absent / unavailable) is logged where it is
      // decided; anything else lands here with its message.
      if (restoring && e is! StoreKeyUnavailableException && e is! StateError) {
        restoreLog(restoreOtherErrorLine(dbPath!, e));
      }
      rethrow;
    }
    diagTrace('B2 store key resolved (null=${storeKey == null}), calling native init');
    try {
      final opening = _backend!;
      // Opening the store and restoring the session takes seconds on a slow
      // machine or network: on a background isolate, never on the UI one. An
      // ephemeral client has no store to open and nothing to restore.
      final key = storeKey == null
          ? const StoreKey.unencrypted()
          : StoreKey(storeKey);
      if (opening is RustSdkBackend && !_testMode && restoring) {
        await opening.initOffUi(dbPath: dbPath, storeKey: key);
      } else {
        await opening.init(dbPath: dbPath, storeKey: key);
      }
    } catch (e) {
      if (restoring) restoreLog(restoreStoreOpenFailedLine(dbPath!, e));
      rethrow;
    }
    diagTrace('B3 native init returned');
  }

  /// Test-only: stands in for the core's in-memory log ring.
  @visibleForTesting
  List<CoreLogLine> Function(int afterSeq)? coreLogReader;

  void _mirrorCoreRestoreLines() {
    try {
      final lines = (coreLogReader ?? pollCoreLog)(0);
      for (final l in lines) {
        final line = restoreCoreLine(l.text);
        if (line != null) restoreLog(line);
      }
    } catch (_) {
      // Mirroring is best effort; the Dart-side reason is already logged.
    }
  }

  /// A restored session whose first sync cannot reach the server stays signed
  /// in (a network failure is not a refusal); say so once.
  void _logFirstSyncFailureOnce() {
    final sync = _sync;
    late final StreamSubscription<String> sub;
    sub = sync.onSyncError.listen((e) {
      sub.cancel();
      restoreLog(restoreKeptOfflineLine(e));
    });
  }

  /// Fill in [AuthUseCase.homeserver] for a session that was RESTORED from
  /// disk rather than created by a login call in this process.
  ///
  /// [AuthUseCase.homeserver] is only ever assigned by its own login/register
  /// methods, so after any cold start (or account switch) the singleton
  /// reports a genuinely logged-in session with `homeserver == null`. Every
  /// consumer that then falls back to the userId's server-name part gets a
  /// URL that cannot resolve: an account `@user:localhost` against a
  /// homeserver on a real host produced `https://localhost/...`, so every
  /// `mxc://` media URL 404'd/connection-refused and ExoPlayer's MediaCodec
  /// stayed at 0. An explicit login masks this, which is why it only ever
  /// showed up on a restored session.
  ///
  /// The address is already on disk: [AccountManager] persists one record per
  /// signed-in account (`userId`, `homeserver`, `dbPath`) — see
  /// account_record.dart, which owns that format. Matching on [dbPath] first
  /// keeps this correct on an install with several accounts. No new storage
  /// and no new write path: this only reads what addAccount already stored.
  ///
  /// Best-effort by design — a missing/empty pref leaves `homeserver` null,
  /// i.e. exactly the previous behaviour, so this can never make a session
  /// worse than it was.
  Future<void> _restoreHomeserverForRestoredSession(String? dbPath) async {
    if (!_auth!.isLoggedIn) return;
    if (_auth!.homeserver != null && _auth!.homeserver!.isNotEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final records =
          prefs.getStringList(kAccountRecordsPrefKey) ?? const <String>[];
      final restored = persistedHomeserverFor(
        records,
        dbPath: dbPath,
        userId: _auth!.userId,
      );
      if (restored != null && restored.isNotEmpty) _auth!.homeserver = restored;
    } catch (_) {
      // No prefs (e.g. a platform channel with no handler in a test) — the
      // userId-derived fallback in resolveMxcUrl still applies.
    }
  }

  // ───── Auth ─────
  Future<void> login(String hs, String user, String password) =>
      _onStore(() => _auth!.login(hs, user, password));
  Future<void> register(
    String hs,
    String user,
    String password, {
    String? displayName,
  }) => _onStore(() => _auth!.register(hs, user, password, displayName: displayName));

  /// REQ-AUTH-XXX (relogin-after-logout): erase this device's matrix-sdk
  /// on-disk store (state, crypto identity, event cache, media cache) and
  /// the at-rest-encryption key for it, then re-open the backend against
  /// the same path so a fresh login on this install starts clean
  /// (matrix-rust-sdk's open would otherwise fail with "the account in
  /// the store doesn't match the account in the constructor" when the
  /// new login's userId differs from the wiped store's). See the
  /// matching `barechat_wipe_store` in native/barechat_core/src/lib.rs.
  ///
  /// Safe to call before [init] (returns cleanly without doing anything
  /// in that case) and idempotent (the underlying FFI ignores missing
  /// files). The at-rest-encryption key is removed via [StoreKeyService]
  /// so the re-init picks a fresh key — leaving the previous account's
  /// key in secure storage would be the silent failure mode this method
  /// exists to prevent.
  Future<void> wipeStore() async {
    _forgetSessionMedia();
    final path = _dbPath;
    if (path == null || path.isEmpty) return;
    final backend = _backend;
    if (backend == null) return;
    // 1. Tear down the live client. The previous session's store handle
    //    would otherwise survive in the rust side and reattach to a
    //    half-deleted directory on the next login.
    _roomLive = false;
    _sessionNumber++;
    _syncOrNull?.stop();
    backend.dispose();
    _backend = null;
    _resetUploadLimit();
    // 2. Wipe on-disk store + at-rest key. After this the directory
    //    either does not exist or is empty.
    await backend.wipeStore(path);
    // Dropping the key is best-effort and must never abort the logout. The
    // secure-storage `delete` goes through the platform's secret service, and
    // a machine that has none (a bare Linux session, a locked keyring, a
    // container) answers with a PlatformException that nothing above this
    // method could catch: the step below never ran, `_backend` stayed null for
    // the rest of the session, and the next room opened a red screen on a
    // hard null check. Leaving the key behind is the honest outcome here and
    // it is logged; taking the app down over it is never right.
    try {
      await _storeKeys.forget(path);
    } catch (e) {
      debugPrint(
        'wipeStore: at-rest key for $path was NOT dropped ($e) — the store '
        'itself is wiped, but a stale key may remain in secure storage',
      );
    }
    // Never waited for: a keyring that does not answer must not hold the
    // sign-out (the keeper reports its own failure).
    unawaited(recoveryKeys.forget(path));
    // 3. Reopen a fresh backend against the same path so the next
    //    [login] starts with an empty store, not the previous session.
    //    `_resolveStoreKey` will mint a new key (no key on disk,
    //    nothing in secure storage) and the FFI will create the
    //    directory from scratch.
    await init(dbPath: path);
  }

  Future<void> logout() async {
    stopSync();
    // The next account may be on another server with another limit.
    _resetUploadLimit();
    await _auth!.logout();
  }

  // START_SIGN_OUT
  // purpose: The one way an account leaves this device: end the session on the
  //   server, then close the client, erase its store and forget the store key.
  // intent: the server is asked first, while there is still a session to ask
  //   with; the device is cleaned whatever the server answers.
  // output: false when the server did not confirm that the session ended.
  // END_SIGN_OUT
  Future<bool> signOut() async {
    var ended = true;
    try {
      await logout();
    } catch (e) {
      ended = false;
      debugPrint('signOut: the session was not ended on the server ($e)');
    }
    await wipeStore();
    return ended;
  }

  Future<void> changePassword(String oldPassword, String newPassword) =>
      _auth!.changePassword(oldPassword, newPassword);

  /// REQ-AUTH-006: permanently deactivate (delete) the account server-side.
  Future<void> deactivateAccount(String password) =>
      _auth!.deactivateAccount(password);

  /// REQ-AUTH-006: probe which UIA stage(s) the homeserver actually
  /// requires to deactivate this account, before prompting for anything —
  /// see [MatrixBackend.deactivateAccountUiaInfo].
  Future<DeactivateUiaInfo> deactivateAccountUiaInfo() =>
      _auth!.deactivateAccountUiaInfo();

  /// REQ-AUTH-006: complete deactivation with a specific UIA stage (e.g. an
  /// SSO-only account's `m.login.sso` fallback acknowledgement) — see
  /// [MatrixBackend.deactivateAccountWithAuth].
  Future<void> deactivateAccountWithAuth(Map<String, dynamic> authData) =>
      _auth!.deactivateAccountWithAuth(authData);

  /// REQ-AUTH-013: refresh the session's access token (no-op if the current
  /// session has no refresh token to use).
  Future<void> refreshAccessToken() => _auth!.refreshAccessToken();

  /// REQ-ROOM-025: export the currently logged-in session as a
  /// passphrase-encrypted blob the UI can save to a file — see
  /// [MatrixBackend.exportSession].
  Future<String> exportSession(String passphrase) =>
      _auth!.exportSession(passphrase);

  /// REQ-ROOM-025: decrypt a previously-exported session file into
  /// [dbPath] (a fresh, not-yet-initialized local storage path) — see
  /// [MatrixBackend.importSession]. Call `init(dbPath: dbPath)` right
  /// after this succeeds to actually restore the session, exactly like
  /// AccountManager's "add account" flow does after a normal login.
  Future<String> importSession(
    String dbPath,
    String exportJson,
    String passphrase,
  ) => _onStore(() => _auth!.importSession(dbPath, exportJson, passphrase));

  /// REQ-AUTH-025/027/009: retry registration after completing one UIA
  /// stage — see [MatrixBackend.registerWithAuth].
  Future<void> registerWithAuth(
    String hs,
    String user,
    String password,
    Map<String, dynamic> authData,
  ) => _onStore(() => _auth!.registerWithAuth(hs, user, password, authData));

  /// REQ-AUTH-001/009/017/020: finish an SSO/CAS login after the browser
  /// redirected back with a `loginToken`.
  Future<void> loginWithToken(String hs, String loginToken) =>
      _onStore(() => _auth!.loginWithToken(hs, loginToken));

  /// REQ-AUTH-020: log in directly with an already-issued access token.
  Future<void> loginWithAccessToken(
    String hs,
    String userId,
    String deviceId,
    String accessToken,
  ) => _onStore(() => _auth!.loginWithAccessToken(hs, userId, deviceId, accessToken));

  /// REQ-AUTH-011/018: resolve a homeserver via real discovery before login.
  Future<String> discoverHomeserver(String input) =>
      _onStore(() => _backend!.discoverHomeserver(input));

  /// REQ-AUTH-007 step 1: request a password-reset email.
  Future<Map<String, String>> requestPasswordReset(String hs, String email) =>
      _onStore(() => _backend!.requestPasswordReset(hs, email));

  /// REQ-AUTH-007/029: resend the password-reset email.
  Future<Map<String, String>> resendPasswordReset(
    String hs,
    String email,
    String clientSecret,
    int sendAttempt,
  ) => _onStore(() => _backend!.resendPasswordReset(hs, email, clientSecret, sendAttempt));

  /// REQ-AUTH-007 step 2: complete a password reset.
  Future<void> confirmPasswordReset(
    String hs,
    String sid,
    String clientSecret,
    String newPassword,
  ) => _onStore(() => _backend!.confirmPasswordReset(hs, sid, clientSecret, newPassword));

  /// REQ-AUTH-025/029: request a registration verification code by email.
  Future<Map<String, String>> requestRegistrationTokenEmail(
    String hs,
    String email,
    int sendAttempt,
  ) => _onStore(() => _backend!.requestRegistrationTokenEmail(hs, email, sendAttempt));

  /// REQ-AUTH-025/029: request a registration verification code by SMS.
  Future<Map<String, String>> requestRegistrationTokenMsisdn(
    String hs,
    String country,
    String phoneNumber,
    int sendAttempt,
  ) => _onStore(() => _backend!.requestRegistrationTokenMsisdn(
    hs,
    country,
    phoneNumber,
    sendAttempt,
  ));

  /// REQ-AUTH-025: submit a received SMS/email verification code to
  /// whatever submit_url the two methods above returned.
  Future<void> submitVerificationToken(
    String submitUrl,
    String sid,
    String clientSecret,
    String token,
  ) => _onStore(() => _backend!.submitVerificationToken(submitUrl, sid, clientSecret, token));

  // ───── Sync ─────
  Future<void> startSync({bool fromLogin = false}) async {
    _sync.start(fromLogin: fromLogin);
  }

  /// True while a sync loop is running (started and not stopped).
  bool get isSyncRunning => _sync.isRunning;

  /// True once the current account's sync has delivered a first batch.

  void stopSync() {
    _sync.stop();
  }

  void cancelRoomNotification(String roomId) =>
      _sync.cancelRoomNotification(roomId);

  // ───── Rooms ─────
  Future<BCRoom?> getRoom(String roomId) => _room.getRoom(roomId);
  Future<List<BCUser>> getMembers(String roomId) => _room.getMembers(roomId);

  /// purpose: A room's members from the local store only (no request, answers
  ///   at once, possibly incomplete); see [getMembers] for the full list.
  Future<List<BCUser>> getMembersLocal(String roomId) =>
      _room.getMembersLocal(roomId);

  /// REQ-FIND-011 (#1574): search the homeserver's user directory by
  /// display name/user id, so a person can be found to start a DM with
  /// without already knowing their exact Matrix ID.
  Future<List<BCUser>> searchUserDirectory(String query, {int limit = 10}) =>
      _room.searchUserDirectory(query, limit: limit);
  Future<List<BCRoom>> getRooms() => _backend!.getRooms();

  // ───── Messages ─────
  Future<String?> sendMessage(String roomId, String contentJson,
          {String? sendToken}) =>
      _backend!.sendMessage(roomId, contentJson, sendToken: sendToken);

  /// [sendMessage] under a transaction id the caller keeps (see [SendsOnce]);
  /// a backend without it sends the ordinary way.
  Future<String?> sendMessageOnce(
    String roomId,
    String contentJson,
    String transactionId,
  ) {
    final b = _backend!;
    return b is SendsOnce
        ? (b as SendsOnce).sendMessageOnce(roomId, contentJson, transactionId)
        : b.sendMessage(roomId, contentJson);
  }

  /// REQ-CHAT-064/065: see [MatrixBackend.getPendingSends].
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) =>
      _backend!.getPendingSends(roomId);
  Future<String?> sendTextMessage(String roomId, String text) => _backend!
      .sendMessage(roomId, jsonEncode({'body': text, 'msgtype': 'm.text'}));

  /// REQ-CALL-001/002/003, REQ-E2EE-006: send a real Matrix call-signaling
  /// event — see [MatrixBackend.sendCallEvent].
  Future<String?> sendCallEvent(
    String roomId,
    String eventType,
    String contentJson,
  ) => _backend!.sendCallEvent(roomId, eventType, contentJson);

  /// Sends an event of [eventType] (a spec `m.sticker`, not an `m.room.message`
  /// with a msgtype) through the persisted send queue when the backend can —
  /// see [TypedEventSender] — else as [sendCallEvent].
  Future<String?> sendEvent(
    String roomId,
    String eventType,
    String contentJson, {
    String? sendToken,
  }) => sendRoomEvent(
    _backend!,
    roomId,
    eventType,
    contentJson,
    sendToken: sendToken,
  );
  Future<String?> sendEdit(
    String roomId,
    String editEventId,
    String newText, {
    String msgtype = 'm.text',
    String? mentionsJson,
    String? originalContentJson,
  }) => _room.sendEdit(
    roomId,
    editEventId,
    newText,
    msgtype: msgtype,
    mentionsJson: mentionsJson,
    originalContentJson: originalContentJson,
  );
  Future<String?> sendReply(
    String roomId,
    String replyToEventId,
    String text, {
    String? mentionsJson,
  }) =>
      _room.sendReply(roomId, replyToEventId, text, mentionsJson: mentionsJson);
  Future<void> sendReaction(String roomId, String eventId, String reaction) =>
      _room.sendReaction(roomId, eventId, reaction);
  Future<void> setTyping(String roomId, bool typing) =>
      _room.setTyping(roomId, typing);
  Future<void> markRead(String roomId, String eventId) =>
      _room.markRead(roomId, eventId);
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) => _room.loadMessages(roomId, from: from, limit: limit);
  Future<void> redact(String roomId, String eventId, {String? reason}) async =>
      _liveRoom.redact(roomId, eventId, reason: reason);
  Future<String?> createRoom({
    String? name,
    String? topic,
    bool isDm = false,
    List<String>? inviteUserIds,
    bool? encrypt,
  }) async {
    final sync = _sync;
    final id = await _backend!.createRoom(
      name: name,
      topic: topic,
      isDm: isDm,
      inviteUserIds: inviteUserIds,
      encrypt: encrypt,
    );
    _listCreated(sync, id, name: name, topic: topic, isDm: isDm);
    return id;
  }

  /// The one place every create goes through: the new room is listed without
  /// waiting for sync.
  void _listCreated(
    SyncUseCase sync,
    String? id, {
    String? name,
    String? topic,
    bool isDm = false,
    bool isSpace = false,
  }) {
    if (id == null || id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    sync.noteCreatedRoom(
      BCRoom(
        id,
        name: name,
        topic: topic,
        isDirectChat: isDm,
        isSpace: isSpace,
        latestEventTime: now,
        joinedAtTime: now,
      ),
    );
  }
  Future<String?> uploadMedia(
    List<int> data,
    String mimeType, {
    String? filename,
  }) => _room.uploadMedia(data, mimeType, filename: filename);

  /// Room-aware upload: encrypts before upload when [roomId] is an encrypted
  /// room (see [MatrixBackend.uploadMediaForRoom]). Used for every timeline
  /// attachment instead of [uploadMedia], which stays plain-only for
  /// non-timeline uploads (avatars, sticker-pack import).
  Future<Map<String, dynamic>?> uploadMediaForRoom(
    String roomId,
    List<int> data,
    String mimeType, {
    String? filename,
  }) =>
      _backend!.uploadMediaForRoom(roomId, data, mimeType, filename: filename);

  /// REQ-CHAT-064/065's media/voice gap: routes an attachment through
  /// matrix-sdk's own persisted send queue — see [MatrixBackend.sendMedia].
  Future<Map<String, dynamic>?> sendMedia(
    String roomId,
    List<int> data,
    String mimeType,
    String filename, {
    String? caption,
    String? replyEventId,
    int? width,
    int? height,
    int? durationMs,
    bool isVoice = false,
    bool videoNote = false,
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
    String? sendToken,
  }) {
    // Kept unsent while it was waiting for its turn: it must not go twice.
    if (!OutgoingFiles.hand(roomId, filename)) {
      return Future.error(const MessageCancelledException());
    }
    OutgoingFiles.sending++;
    return _backend!
        .sendMedia(
          roomId,
          data,
          mimeType,
          filename,
          caption: caption,
          replyEventId: replyEventId,
          width: width,
          height: height,
          durationMs: durationMs,
          isVoice: isVoice,
          videoNote: videoNote,
          thumbnailBytes: thumbnailBytes,
          thumbnailMimeType: thumbnailMimeType,
          thumbnailWidth: thumbnailWidth,
          thumbnailHeight: thumbnailHeight,
          sendToken: sendToken,
        )
        .whenComplete(OutgoingFiles.sent);
  }

  /// Before this account's store is closed: waits up to [limit] for the files
  /// being sent to be safe in the send queue, then keeps the rest unsent in
  /// their chats. Returns how many were kept, and so are not on their way.
  Future<int> keepUnsentMedia({
    Duration limit = const Duration(seconds: 10),
  }) async {
    final b = _backend;
    if (b is! KeepsUnsentMedia) return 0;
    final keeper = b as KeepsUnsentMedia;
    final waited = Stopwatch()..start();
    if (!OutgoingFiles.isEmpty) {
      await OutgoingFiles.drained().timeout(limit, onTimeout: () {});
    }
    final rest = limit - waited.elapsed;
    var kept = await keeper.holdUnqueuedMedia(
      rest.isNegative ? Duration.zero : rest,
    );
    for (final file in OutgoingFiles.takeAll()) {
      final data = await file.bytes();
      if (keeper.holdMedia(
        file.roomId,
        data,
        file.mime,
        file.name,
        file.caption,
      )) {
        kept++;
      }
    }
    return kept;
  }
  Future<bool> cancelSend(String roomId, String localId) =>
      _backend!.cancelSend(roomId, localId);
  Future<Map<String, dynamic>?> prepareStickerMedia(
    String roomId,
    String mxcUrl,
  ) => _backend!.prepareStickerMedia(roomId, mxcUrl);

  /// Downloads + decrypts an encrypted attachment to a local cache file,
  /// returning its path (see [MatrixBackend.decryptMedia]).
  Future<String?> decryptMedia(String jobId, String fileJson) =>
      _backend!.decryptMedia(jobId, fileJson);

  /// Total bytes used by the on-disk decrypted-media cache (REQ-PLAT-026).
  Future<int> mediaCacheSize() => _backend!.mediaCacheSize();

  int? _serverUploadLimit;
  Future<void>? _limitFetch;
  DateTime? _limitFetchFailedAt;
  // Bumped whenever the account or backend changes, so a lookup that was
  // started for the old one cannot set the limit of the new one.
  int _limitEpoch = 0;

  /// Earliest a failed limit lookup is tried again. A failure (network cut,
  /// server still starting) used to end the lookups for the whole session.
  @visibleForTesting
  static Duration limitRetryAfter = const Duration(seconds: 20);

  /// Longest [serverUploadLimit] waits for a lookup that is running.
  @visibleForTesting
  static Duration limitWait = const Duration(seconds: 3);

  /// Pictures and file paths of the session being left.
  void _forgetSessionMedia() {
    OutgoingPreview.clear();
    EncryptedMediaCache.forgetSession();
  }

  void _resetUploadLimit() {
    _serverUploadLimit = null;
    _limitFetch = null;
    _limitFetchFailedAt = null;
    _limitEpoch++;
  }

  void _startLimitFetchIfDue() {
    if (_serverUploadLimit != null || _limitFetch != null || _backend == null) {
      return;
    }
    final failedAt = _limitFetchFailedAt;
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < limitRetryAfter) {
      return;
    }
    final b = _backend!;
    final epoch = _limitEpoch;
    late final Future<void> fetch;
    fetch = () async {
      try {
        final v = await b.mediaUploadLimit();
        if (epoch != _limitEpoch) return;
        if (v > 0) {
          _serverUploadLimit = v;
          _limitFetchFailedAt = null;
        } else {
          _limitFetchFailedAt = DateTime.now();
        }
      } catch (_) {
        if (epoch == _limitEpoch) _limitFetchFailedAt = DateTime.now();
      } finally {
        if (epoch == _limitEpoch) _limitFetch = null;
      }
    }();
    _limitFetch = fetch;
  }

  /// The last known homeserver upload limit in bytes, or null when unknown.
  /// Never waits on the network: it starts a background lookup when none is
  /// running (a failed one is repeated no sooner than [limitRetryAfter]) and
  /// returns null until it lands, which keeps the local ceiling.
  int? get serverUploadLimitBytes {
    _startLimitFetchIfDue();
    return _serverUploadLimit;
  }

  /// Like [serverUploadLimitBytes], but waits up to [limitWait] for a lookup
  /// that is running, so the first send of a session is checked too. Null
  /// when the limit is still unknown after that; the UI isolate is never
  /// blocked (the lookup runs on its own isolate).
  Future<int?> serverUploadLimit() async {
    final known = serverUploadLimitBytes;
    if (known != null) return known;
    final fetch = _limitFetch;
    if (fetch == null) return null;
    await fetch.timeout(limitWait, onTimeout: () {});
    return _serverUploadLimit;
  }

  Future<void> archiveSentMedia(List<int> bytes) =>
      _backend!.archiveSentMedia(bytes);
  Future<int> mediaArchiveSize() => _backend!.mediaArchiveSize();
  Future<int> deleteMediaArchive() => _backend!.deleteMediaArchive();

  /// Clears the decrypted-media cache; returns bytes freed (REQ-PLAT-026).
  Future<int> clearMediaCache() => _backend!.clearMediaCache();

  /// Prunes [decryptMedia]'s on-disk cache (see [MatrixBackend.pruneMediaCache]).
  Future<int> pruneMediaCache({int maxAgeSecs = 0, int maxTotalMb = 0}) =>
      _onStore(
        () => _backend!.pruneMediaCache(
          maxAgeSecs: maxAgeSecs,
          maxTotalMb: maxTotalMb,
        ),
      );

  // ───── Spaces (REQ-ROOM-001/002/004/007/013) ─────
  Future<String?> createSpace({
    String? name,
    String? topic,
    List<String>? inviteUserIds,
  }) async {
    final sync = _sync;
    final id = await _space.createSpace(
      name: name,
      topic: topic,
      inviteUserIds: inviteUserIds,
    );
    _listCreated(sync, id, name: name, topic: topic, isSpace: true);
    return id;
  }
  Future<List<BCSpaceChild>> getSpaceChildren(String spaceId) =>
      _space.getChildren(spaceId);
  Future<BCHierarchyPage> getSpaceHierarchy(String spaceId, {String? from}) =>
      _backend!.getSpaceHierarchy(spaceId, from: from);
  Future<BCThreadPage> getThreadRelations(String roomId, String threadRootId,
          {String? from}) =>
      _backend!.getThreadRelations(roomId, threadRootId, from: from);
  Future<void> markThreadRead(
          String roomId, String threadRootId, String eventId) =>
      _backend!.markThreadRead(roomId, threadRootId, eventId);
  Future<List<BCThreadReceipt>> getThreadReceipts(
          String roomId, String threadId, String eventId) =>
      _backend!.getThreadReceipts(roomId, threadId, eventId);
  Future<void> addSpaceChild(
    String spaceId,
    String childRoomId, {
    bool suggested = false,
    String? order,
  }) =>
      _space.addChild(spaceId, childRoomId, suggested: suggested, order: order);
  Future<void> removeSpaceChild(String spaceId, String childRoomId) =>
      _space.removeChild(spaceId, childRoomId);

  // ───── Moderation ─────
  /// REQ-PLAT-031: also drops the Android dynamic conversation shortcut
  /// published for this room's notifications (see
  /// ConversationShortcuts/sync_usecase.dart's `_showRoomNotification`) —
  /// this is the one call-site every "leave room" UI path already funnels
  /// through (room_settings.dart's Leave/Forget buttons, chat_view.dart's
  /// own leave action), so hooking cleanup here covers all of them without
  /// new UI. Best-effort/no-op if no shortcut was ever published for this
  /// room (e.g. it never had a notification fire) or on non-Android
  /// platforms.
  Future<void> leaveRoom(String roomId) async {
    await _liveRoom.leaveRoom(roomId);
    unawaited(ConversationShortcuts.remove(roomId));
  }

  Future<void> joinRoom(String roomId, {List<String> via = const []}) async {
    await _room.joinRoom(roomId, via: via);
    _sync.markJoined(roomId);
  }

  /// One page of the public room directory, made by the core (REQ-ROOM-023,
  /// REQ-FIND-012): the shell only renders it. See [PublicRoomsSource].
  Future<Map<String, dynamic>> publicRooms({
    String? server,
    String? since,
    String? searchTerm,
    int limit = 50,
  }) {
    final backend = _backend;
    if (backend == null) {
      return Future.error(StateError('backend not initialized'));
    }
    return publicRoomsOf(
      backend,
      server: server,
      since: since,
      searchTerm: searchTerm,
      limit: limit,
    );
  }
  Future<void> knockRoom(String roomIdOrAlias, {String? reason}) =>
      _backend!.knockRoom(roomIdOrAlias, reason: reason);
  Future<void> inviteUser(String roomId, String userId) =>
      _room.inviteUser(roomId, userId);
  Future<void> kickUser(String roomId, String userId, {String? reason}) async =>
      _liveRoom.kickUser(roomId, userId, reason: reason);
  Future<void> banUser(String roomId, String userId, {String? reason}) async =>
      _liveRoom.banUser(roomId, userId, reason: reason);
  Future<void> unbanUser(String roomId, String userId) =>
      _room.unbanUser(roomId, userId);
  Future<void> setPowerLevel(String roomId, String userId, int level) =>
      _backend!.setPowerLevel(roomId, userId, level);
  Future<void> forgetRoom(String roomId) async {
    await _backend!.forget(roomId);
    await eraseRoomMedia(roomId);
  }

  /// Erases cached/archived decrypted media of locally erased messages.
  Future<void> eraseMedia(List<String> mxcUrls) async {
    final b = _backend;
    if (b is RustSdkBackend) await b.eraseMedia(mxcUrls);
  }

  /// Erases every cached/archived decrypted media of a forgotten room.
  Future<void> eraseRoomMedia(String roomId) async {
    final b = _backend;
    if (b is RustSdkBackend) await b.eraseRoomMedia(roomId);
  }
  Future<void> enableEncryption(String roomId) async {
    await _backend!.enableEncryption(roomId);
    _sync.markEncrypted(roomId);
  }
  Future<String> abortPendingSend(String roomId, String txnId) =>
      _backend!.abortPendingSend(roomId, txnId);
  Future<String> retryPendingSend(String roomId, String txnId) =>
      _backend!.retryPendingSend(roomId, txnId);
  Future<void> discardRoomKey(String roomId) =>
      _backend!.discardRoomKey(roomId);

  /// REQ-E2EE-007: real local message-cache purge for one room — see
  /// MatrixBackend.clearMessageCache's doc comment.
  Future<void> clearMessageCache(String roomId) =>
      _backend!.clearMessageCache(roomId);
  Future<void> setUnreadFlag(String roomId, bool unread) =>
      _backend!.setUnreadFlag(roomId, unread ? 1 : 0);
  Future<String?> getRoomNotificationMode(String roomId) =>
      _backend!.getRoomNotificationMode(roomId);
  Future<void> setRoomNotificationMode(String roomId, String mode) =>
      _backend!.setRoomNotificationMode(roomId, mode);
  Future<void> unmuteRoom(String roomId, bool isEncrypted, bool isOneToOne) =>
      _backend!.unmuteRoom(roomId, isEncrypted, isOneToOne);
  Future<void> setRoomFavourite(String roomId, bool isFavourite) =>
      _backend!.setRoomFavourite(roomId, isFavourite);
  Future<void> setRoomLowPriority(String roomId, bool isLowPriority) =>
      _backend!.setRoomLowPriority(roomId, isLowPriority);
  Future<void> setRoomArchived(String roomId, bool isArchived) =>
      _backend!.setRoomArchived(roomId, isArchived);
  Future<List<BCSearchResult>> searchMessages(String query) =>
      _backend!.searchMessages(query);
  Future<void> setIsDirect(String roomId, bool direct) =>
      _backend!.setIsDirect(roomId, direct ? 1 : 0);
  Future<void> sendPollResponse(
    String roomId,
    String pollEventId,
    List<String> answerIds,
  ) => _backend!.sendPollResponse(roomId, pollEventId, answerIds);
  Future<String?> getAccessToken() => _backend!.getAccessToken();

  /// REQ-MISC-016 (MSC4133): custom profile fields.
  Future<void> setProfileField(String key, String value) =>
      _backend!.setProfileField(key, value);
  Future<String?> getProfileField(String key) => _backend!.getProfileField(key);
  Future<void> deleteProfileField(String key) =>
      _backend!.deleteProfileField(key);
  Future<List<Map<String, String>>> listCustomProfileFields() =>
      _backend!.listCustomProfileFields();
  Future<void> ignoreUser(String userId) => _backend!.ignoreUser(userId);
  Future<void> reportContent(String roomId, String eventId, {String? reason}) =>
      _backend!.reportContent(roomId, eventId, reason: reason);
  Future<void> deleteDevice(String deviceId) =>
      _backend!.deleteDevice(deviceId);
  Future<void> deleteDeviceWithPassword(String deviceId, String password) =>
      _backend!.deleteDeviceWithPassword(deviceId, password);
  Future<void> renameDevice(String deviceId, String displayName) =>
      _backend!.renameDevice(deviceId, displayName);
  Future<Map<String, dynamic>> checkRecoveryKey(String key) =>
      _backend!.checkRecoveryKey(key);
  Future<Map<String, dynamic>> newRecoveryKey() => _backend!.newRecoveryKey();
  Future<String?> getEvent(String roomId, String eventId) =>
      _backend!.getEvent(roomId, eventId);
  Future<String?> getStateEvent(String roomId, String eventType) =>
      _backend!.getStateEvent(roomId, eventType);

  /// REQ-EMOJI-006/REQ-EMOJI-019: a room's MSC2545 custom-emoji image pack.
  Future<String?> getRoomImagePack(String roomId) =>
      _backend!.getRoomImagePack(roomId);

  /// REQ-EMOJI-006: the caller's own account-wide MSC2545 image pack.
  Future<String?> getUserImagePack() => _backend!.getUserImagePack();

  /// REQ-CHAT-052: send a well-formed custom state event.
  Future<String?> sendStateEvent(
    String roomId,
    String eventType,
    String stateKey,
    String contentJson,
  ) => _backend!.sendStateEvent(roomId, eventType, stateKey, contentJson);

  /// REQ-CHAT-046/REQ-MISC-006 (MSC3489 live location beacon).
  Future<String?> startLocationBeacon(
    String roomId,
    String description,
    int timeoutMs,
  ) => _backend!.startLocationBeacon(roomId, description, timeoutMs);
  Future<String?> sendBeaconUpdate(
    String roomId,
    String beaconInfoEventId,
    String geoUri,
  ) => _backend!.sendBeaconUpdate(roomId, beaconInfoEventId, geoUri);
  Future<String?> stopLocationBeacon(String roomId) =>
      _backend!.stopLocationBeacon(roomId);

  /// REQ-CHAT-013: per-recipient read receipts for a "Message Info" sheet.
  Future<List<Map<String, dynamic>>> getReceipts(
    String roomId,
    String eventId,
  ) => _backend!.getReceipts(roomId, eventId);

  /// local-history: see [MatrixBackend.getReadUpTo].
  Future<Map<String, dynamic>> getReadUpTo(String roomId) =>
      _backend!.getReadUpTo(roomId);

  /// REQ-CHAT-060: a user's last-known presence (local store, no network).
  Future<Map<String, dynamic>?> getPresence(String userId) =>
      _backend!.getPresence(userId);
  Future<void> unignoreUser(String userId) => _backend!.unignoreUser(userId);

  /// REQ-MOD-002: the caller's current ignore list, so the timeline can
  /// filter an ignored user's messages out of the rendered view.
  Future<List<String>> getIgnoredUsers() => _backend!.getIgnoredUsers();

  /// REQ-CHAT-045: see [MatrixBackend.resolveMentions].
  Future<Map<String, dynamic>> resolveMentions(
          String text, List<BCUser> members) =>
      _backend!.resolveMentions(text, members);
  Future<void> setAvatar(String roomId, String mxcUrl) =>
      _backend!.setAvatar(roomId, mxcUrl);

  // ───── Room settings ─────
  Future<void> setRoomName(String roomId, String name) =>
      _room.setRoomName(roomId, name);
  Future<void> setRoomTopic(String roomId, String topic) =>
      _room.setRoomTopic(roomId, topic);
  Future<void> pinEvent(String roomId, String eventId) =>
      _backend!.pinEvent(roomId, eventId);
  Future<void> unpinEvent(String roomId, String eventId) =>
      _backend!.unpinEvent(roomId, eventId);

  // ───── Profile ─────
  Future<String> getOwnDisplayName() => _room.getOwnDisplayName();
  Future<String> getOwnAvatarUrl() => _room.getOwnAvatarUrl();
  Future<void> setDisplayName(String name) => _room.setDisplayName(name);
  /// The own picture each time this app writes it ('' when removed): what
  /// outlives the settings page, such as the rail, follows it.
  Stream<String> get onOwnAvatarChanged => _ownAvatar.stream;
  final _ownAvatar = StreamController<String>.broadcast();
  Future<void> setOwnAvatar(String mxcUrl) async {
    await _room.setOwnAvatar(mxcUrl);
    _ownAvatar.add(mxcUrl);
  }

  // ───── E2EE / Backup ─────
  Future<Map<String, dynamic>> backupState() async {
    final json = await _backend!.backupState();
    return jsonDecode(json) as Map<String, dynamic>;
  }

  Future<void> enableBackup() => _backend!.enableBackup();

  /// REQ-MISC-013: restore encrypted room history from a recovery key.
  Future<void> recoverBackup(String recoveryKey) =>
      _backend!.recoverBackup(recoveryKey);

  // ───── E2EE ─────
  Future<List<BCDevice>> getDevices(String userId) =>
      _backend!.getDevices(userId);
  Future<void> verifyDevice(String userId, String deviceId) =>
      _backend!.verifyDevice(userId, deviceId);

  /// REQ-E2EE-008: authoritative cross-signing state from matrix-sdk
  /// (`{has_master, has_self_signing, has_user_signing}`), rather than the
  /// `cross_signing_set_up_<uid>` preference that only records whether THIS
  /// device did the setup. Was missing from this facade entirely, which is
  /// how devices_page.dart ended up trusting the local flag alone — see
  /// scripts/check_backend_reachability.py and that file's comment.
  Future<Map<String, dynamic>> crossSigningStatus() =>
      _backend!.crossSigningStatus();

  Future<void> bootstrapCrossSigning() => _backend!.bootstrapCrossSigning();

  /// REQ-AUTH-026: retry bootstrapCrossSigning with a UIA password response.
  Future<void> bootstrapCrossSigningWithPassword(String password) =>
      _backend!.bootstrapCrossSigningWithPassword(password);
  Future<String> getSsoUrl(String homeserver, String redirectUrl) =>
      _onStore(() => _backend!.getSsoUrl(homeserver, redirectUrl));

  /// REQ-ARCH-001 core-bypass migration: UIA fallback web URL built in core.
  Future<String> uiaFallbackUrl(String homeserver, String stage, String session) =>
      _onStore(() => _backend!.uiaFallbackUrl(homeserver, stage, session));

  // ───── REQ-E2EE-001 / REQ-CHAT-050: interactive SAS device verification ─────
  Future<List<Map<String, dynamic>>> verificationIncoming() =>
      _backend!.verificationIncoming();
  Future<void> verificationStart(String userId, String deviceId) =>
      _backend!.verificationStart(userId, deviceId);
  Future<void> verificationAccept(String userId, String flowId) =>
      _backend!.verificationAccept(userId, flowId);
  Future<Map<String, dynamic>> verificationStatus() =>
      _backend!.verificationStatus();
  Future<void> verificationConfirm() => _backend!.verificationConfirm();
  Future<void> verificationMismatch() => _backend!.verificationMismatch();
  Future<void> verificationCancel() => _backend!.verificationCancel();

  // ───── Stories (REQ-CHAT-016 / REQ-MISC-018) ─────
  // See MatrixBackend's doc comments for the full contract.
  Future<String?> ensureStoryRoom() => _backend!.ensureStoryRoom();
  Future<String?> postStory(
    String roomId,
    List<int> data,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  }) => _backend!.postStory(
    roomId,
    data,
    mimeType,
    storyMediaMsgtype,
    filename: filename,
    overlayText: overlayText,
    overlayDx: overlayDx,
    overlayDy: overlayDy,
  );
  Future<void> inviteStoryViewer(String userId) =>
      _backend!.inviteStoryViewer(userId);
  Future<void> removeStoryViewer(String userId) =>
      _backend!.removeStoryViewer(userId);
  Future<List<Map<String, dynamic>>> listStoryViewers() =>
      _backend!.listStoryViewers();
  Future<List<Map<String, dynamic>>> storyFeed() => _backend!.storyFeed();
  Future<List<Map<String, dynamic>>> getStoryItems(String roomId) =>
      _backend!.getStoryItems(roomId);
  Future<void> markStorySeen(String roomId, String eventId) =>
      _backend!.markStorySeen(roomId, eventId);
  Future<void> deleteStory(String roomId, String eventId) =>
      _backend!.deleteStory(roomId, eventId);

  // ───── MXC ─────
  String resolveMxc(String mxcUrl) =>
      resolveMxcUrl(mxcUrl, homeserver: _auth?.homeserver, userId: userId);

  /// REQ-MEDIA-039/041: the `Authorization` header every `resolveMxc`-built
  /// URL now needs (see [resolveMxcUrl]'s doc comment) — `null` whenever
  /// there's no live session to read a token from (logged out, not yet
  /// initialized), in which case callers should just omit the header
  /// rather than send a request that can only 401.
  Map<String, String>? get mediaAuthHeaders {
    final token = _backend?.getAccessTokenSync();
    return (token == null || token.isEmpty)
        ? null
        : {'Authorization': 'Bearer $token'};
  }

  /// REQ-MEDIA-039/041: downloads plain Matrix media through the core (the
  /// authenticated media endpoint, token refresh included) instead of a Dart
  /// HTTP client holding the bearer token. [request] names the media (`mxc`
  /// or a resolved media `url`) and the `dest` file to write.
  Future<Map<String, dynamic>> downloadMedia(Map<String, dynamic> request) =>
      _backend!.downloadMedia(request);

  @override
  void dispose() {
    // [_sync] is `late` and only assigned at the end of a successful [init];
    // an exit request can arrive while start-up is still running or after it
    // failed. Reading it through [_syncOrNull] keeps this teardown from
    // throwing there and leaving the native client (and its runtime) alive.
    final sync = _syncOrNull;
    _roomLive = false;
    _sessionNumber++;
    _forgetSessionMedia();
    sync?.stop();
    sync?.dispose();
    _backend?.dispose();
    _backend = null;
    _hasSynced = false;
    super.dispose();
  }
}
