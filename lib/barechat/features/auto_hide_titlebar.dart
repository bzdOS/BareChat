// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AUTO_HIDE_TITLEBAR
/// purpose: REQ-PLAT-005 (#3319 remainder) — a "convergent/mobile-Linux
/// mode" setting on the desktop platform-settings page (`BCPlatformSettings`)
/// that removes the window's title bar entirely, the same way phone-shell
/// Linux desktops (e.g. Phosh, Plasma Mobile) run every app without one
/// since there's no window-manager chrome concept on a phone screen.
/// intent: linux/my_application.cc decides once, at window creation, whether
/// to use a GtkHeaderBar (GNOME) or a traditional WM-drawn titlebar
/// (everywhere else — see that file's `use_header_bar` logic) — there was no
/// way to remove it afterward. Unlike that decision, "hide the title bar" can
/// be toggled at any time once the window already exists, exactly like
/// WindowTheme's dark-mode toggle, so this follows the identical pattern:
/// same MethodChannel shape, same platform gating, same best-effort
/// no-throw contract.
/// END_AUTO_HIDE_TITLEBAR
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AutoHideTitlebar {
  static const MethodChannel _channel = MethodChannel(
    'im.barechat/auto_hide_titlebar',
  );

  /// Applies [enabled] to the native GTK window chrome, hiding (or
  /// restoring) the title bar. No-op on every platform other than Linux (no
  /// such channel is registered anywhere else) and swallows any failure —
  /// this must never be able to crash startup or a settings-page interaction
  /// just because the native handler is missing (e.g. an older bundle) or
  /// the platform channel throws in a test harness. Gated on
  /// [defaultTargetPlatform] (not dart:io's `Platform.isLinux`) so tests can
  /// simulate every platform via `debugDefaultTargetPlatformOverride`, the
  /// same convention WindowTheme.apply/ScreenSecurity.apply already use for
  /// their own platform-gated channels.
  static Future<void> apply(bool enabled) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.linux) return;
    try {
      await _channel.invokeMethod<void>('setEnabled', enabled);
    } catch (_) {
      // Best-effort only — see class doc.
    }
  }
}
