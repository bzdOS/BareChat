// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_DESKTOP_EXIT
/// purpose: Tear the backend down when a desktop window is closed.
///
/// On a desktop the window can be gone while the process lives on: the
/// native client owns a tokio runtime (native/barechat_core/src/store.rs)
/// whose workers keep the process alive until the client handle is
/// destroyed. The window-close path never called [BareChatBackend.dispose],
/// so a relaunch with a restored session (extra sync/redecrypt work running)
/// could stay alive after its window was closed. This controller is the one
/// exit-lifecycle hook: it disposes every backend of the process (the active
/// singleton and each background account session), then lets the platform
/// exit.
///
/// The teardown is idempotent: the platform may ask more than once (a window
/// close and a Ctrl+Q both arrive here), and destroying an already-destroyed
/// client is a use-after-free, not a caught error.
// END_DESKTOP_EXIT

// START_DESKTOP_EXIT_DECL
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/desktop_prefs_store.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// END_DESKTOP_EXIT_DECL

// START_DESKTOP_EXIT_CONTROLLER
/// The one desktop exit-lifecycle hook (see the module contract above).
class DesktopExitController {
  static final DesktopExitController _instance = DesktopExitController._();
  factory DesktopExitController() => _instance;
  DesktopExitController._();

  AppLifecycleListener? _listener;
  bool _tornDown = false;

  /// Test seam: replaces the real backend teardown so a unit test can watch
  /// the exit path without opening a native client.
  @visibleForTesting
  static Future<void> Function()? teardownOverrideForTest;

  /// Test-only: forget the one-shot state so the next test starts clean.
  @visibleForTesting
  void resetForTest() {
    _listener?.dispose();
    _listener = null;
    _tornDown = false;
    teardownOverrideForTest = null;
  }

  static bool get isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// Registers the hook. Idempotent, and a no-op off desktop, where the
  /// process is ended by the OS and there is no exit request to answer.
  void init() {
    if (_listener != null || !isDesktop) return;
    _listener = AppLifecycleListener(onExitRequested: handleExitRequest);
  }

  /// The platform's exit request (window close, Ctrl+Q): dispose first, then
  /// let it exit. A teardown that fails must not hold the exit back — the
  /// process is ending either way.
  Future<AppExitResponse> handleExitRequest() async {
    await _teardown();
    return AppExitResponse.exit;
  }

  /// Ctrl+Q path: same teardown, then the platform's own quit as before.
  Future<void> requestExit() async {
    await _teardown();
    SystemNavigator.pop();
  }

  Future<void> _teardown() async {
    if (_tornDown) return;
    _tornDown = true;
    // The line a red run's app.log needs: a window that disappears with this
    // before it was closed by the platform, one that disappears without it
    // died on its own (a crash keeps no exit code in this harness).
    debugPrint('[BareChat] desktop exit teardown: exit request received');
    try {
      final override = teardownOverrideForTest;
      if (override != null) {
        await override();
        return;
      }
      // Background sessions first: each holds its own native client, and the
      // active one is the last to go.
      await BareChatBackend().keepUnsentMedia(
        limit: const Duration(seconds: 5),
      );
      AccountManager().disposeBackgroundSessions();
      BareChatBackend().dispose();
    } catch (e) {
      debugPrint('[BareChat] desktop exit teardown failed: $e');
    } finally {
      // Preferences are written off this isolate: wait for what is queued.
      await DesktopPrefsStore.settle().timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
    }
  }
}
// END_DESKTOP_EXIT_CONTROLLER
