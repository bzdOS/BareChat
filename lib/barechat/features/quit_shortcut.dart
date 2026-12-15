// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-012 (#2572 "Add a keyboard shortcut to quit"): Ctrl+Q
/// (Linux/Windows) or Cmd+Q (macOS) quits the app. Desktop-only —
/// mobile users with a hardware/bluetooth keyboard shouldn't have Ctrl+Q
/// unexpectedly close the app, and this isn't what the requirement (a
/// desktop user's keyboard shortcut) or its issue is about.
///
/// Wrapped around the whole app rather than any one screen, so it works no
/// matter which screen/dialog currently holds focus. This mirrors the
/// existing per-screen shortcuts (e.g. Ctrl+F in chat_list.dart/
/// chat_view.dart's own `Focus.onKeyEvent`): those already return
/// `KeyEventResult.ignored` for keys they don't handle, which is exactly
/// what lets an ancestor `CallbackShortcuts` like this one still see the
/// key event.
import 'dart:async';

import 'package:barechat/barechat/features/desktop_exit.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Quits the app: the desktop exit-lifecycle teardown first (see
/// desktop_exit.dart), then the standard `SystemNavigator.pop()`
/// platform-channel call (`SystemChannels.platform`, method
/// `SystemNavigator.pop`) that Flutter's desktop embedders (GTK on Linux,
/// Win32, and AppKit on macOS) already wire up to close the app's
/// window/process.
void quitApp() {
  unawaited(DesktopExitController().requestExit());
}

class QuitShortcuts extends StatelessWidget {
  final Widget child;
  const QuitShortcuts({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    if (!PlatformInfos.isDesktop) return child;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyQ):
            quitApp,
        LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyQ):
            quitApp,
      },
      child: child,
    );
  }
}
