// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BACKGROUND_ACCOUNT_SESSION
/// purpose: A live sync + notification session for a signed-in account that
/// is NOT the currently active/foreground one (see [AccountManager] in
/// account_manager.dart).
///
/// REQ-AUTH-004/REQ-PUSH-008: BareChat's shared [BareChatBackend] singleton
/// (lib/barechat/barechat_backend.dart) always represents exactly one
/// "foreground" account — the one displayed in the chat list/chat view/
/// settings. Before this class existed, switching accounts disposed the
/// previous account's [RustSdkBackend]/[SyncUseCase] entirely, so an
/// inactive-but-still-signed-in account never synced and never produced
/// notifications. This class gives such an account its OWN independent
/// [RustSdkBackend] + [SyncUseCase] pair — a distinct matrix-rust-sdk
/// client handle (native/barechat_core/src/lib.rs's `barechat_init` always
/// returns a fresh, independent handle; nothing there is a shared
/// singleton) against that account's own on-disk store — so it keeps
/// polling and showing notifications for its own rooms exactly like the
/// active account does, entirely independent of whichever account
/// [BareChatBackend] currently represents.
///
/// Deliberately thin: no [AuthUseCase]/[RoomUseCase]/[SpaceUseCase] — no UI
/// in this app ever addresses a background account directly (only the
/// active account is ever shown on screen), so those would be unused
/// weight and extra surface for bugs. If a future screen needs to interact
/// with a background account directly, [AccountManager.switchTo] promotes
/// it to active first.
///
/// Safety invariant this class exists to uphold: a given account's on-disk
/// store (a whole directory — matrix-rust-sdk's sqlite_store, not a single
/// file) must never be opened by two live client handles at once. Callers
/// (AccountManager) are responsible for never starting a background session
/// for the same account the active singleton is currently using — see
/// AccountManager._startBackgroundSessionForUserId's own dbPath guard.
// END_BACKGROUND_ACCOUNT_SESSION

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart'
    show BareChatBackend, resolveMxcUrl;
import 'package:barechat/barechat/diag_trace.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';

class BackgroundAccountSession {
  final String userId;
  final RustSdkBackend backend;
  final SyncUseCase sync;

  BackgroundAccountSession._(this.userId, this.backend, this.sync);

  /// Starts a background session for [userId], restoring its session from
  /// [dbPath] (matrix-rust-sdk's `barechat_init` restores a previously
  /// persisted login automatically, the same restore [BareChatBackend.init]
  /// already relies on for the active account). Returns null (disposing
  /// the freshly-opened handle) if [dbPath] doesn't actually hold a valid,
  /// already-logged-in session — nothing to sync in that case, e.g. an
  /// account entry left over from a login that never fully completed.
  static Future<BackgroundAccountSession?> start({
    required String userId,
    required String homeserver,
    required String dbPath,
    @visibleForTesting RustSdkBackend Function()? backendFactory,
  }) async {
    final backend = (backendFactory ?? RustSdkBackend.new)();
    await diagTraced('TL bgInit', () => backend.initOffUi(dbPath: dbPath));
    if (!backend.isLoggedIn) {
      backend.dispose();
      return null;
    }
    final sync = SyncUseCase(
      backend,
      resolveMxc: (mxc) =>
          resolveMxcUrl(mxc, homeserver: homeserver, userId: backend.userId),
      accountKey: userId,
      // REQ-PLAT-034: `FlutterLocalNotificationsPlugin()` is a process-wide
      // singleton whose `.initialize()` unconditionally overwrites the
      // stored response-callback, even to null if the caller omits one —
      // omitting this here would silently null out the REAL handler
      // `PushUseCase.init()` already registered on `BareChatBackend`
      // (`notificationResponseHandler`), breaking Reply/Mark-as-read for
      // every account, active one included, the moment any background
      // session starts. Passing the same real handler through keeps this
      // instance's own `.initialize()` call a no-op for that field instead
      // of a regression of the exact bug REQ-PLAT-034 already fixed once.
      onNotificationResponse: BareChatBackend().notificationResponseHandler,
    );
    await sync.initNotifications();
    sync.start();
    return BackgroundAccountSession._(userId, backend, sync);
  }

  /// Stops this account's sync loop and fully tears down its OWN backend
  /// handle (native `barechat_destroy` — aborts its sync task and drops its
  /// client/store connections synchronously) — never touches any other
  /// account's session/handle.
  void dispose() {
    sync.dispose();
    backend.dispose();
  }
}
