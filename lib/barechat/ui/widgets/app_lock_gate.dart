// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_APP_LOCK_GATE
/// purpose: Shows AppLockScreen on top of the app when app lock is enabled —
///   at cold start and whenever the app returns from the background, on a
///   desktop also after its window was hidden or minimized. With or without a
///   signed-in account. REQ-MISC-002, REQ-PLAT-017, REQ-PLAT-018.
/// intent: Wired into MaterialApp.router's `builder` (see
///   lib/widgets/fluffy_chat_app.dart), so it renders inside the exact same
///   Theme the rest of the app resolved — not a separate, unstyled screen
///   (REQ-THEME-008 / REQ-THEME-009).
/// END_APP_LOCK_GATE
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/app_lock_screen.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';

class AppLockGate extends StatefulWidget {
  final Widget child;
  const AppLockGate({required this.child, super.key});

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  late bool _locked;

  bool get _shouldLock =>
      PlatformInfos.supportsAppLock && AppState().appLockEnabled;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _locked = _shouldLock;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A desktop is never `paused`: a hidden or minimized window is `hidden`.
    final left =
        state == AppLifecycleState.paused ||
        (state == AppLifecycleState.hidden && PlatformInfos.isDesktop);
    if (left && _shouldLock) {
      setState(() => _locked = true);
      // Drawn now, so the window does not come back showing what it had.
      WidgetsBinding.instance.scheduleForcedFrame();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_shouldLock || !_locked) return widget.child;
    return AppLockScreen(onUnlocked: () => setState(() => _locked = false));
  }
}
