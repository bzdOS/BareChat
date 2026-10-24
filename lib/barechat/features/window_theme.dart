// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_WINDOW_THEME
/// purpose: REQ-PLAT-005 (#3319) — make the "Window theme" control on the
/// desktop platform-settings page (`BCPlatformSettings`) actually do
/// something, instead of being a `DropdownButton` with `onChanged: (_) {}`.
/// intent: BareChat's own window chrome (GTK header bar / traditional
/// titlebar, see linux/my_application.cc) is decided once, at window
/// creation, from the desktop environment — there's no per-user "make my
/// title bar dark/light" knob today. `gtk-application-prefer-dark-theme` is
/// the standard, documented GtkSettings property GTK3 apps use to force a
/// dark variant of the active theme (most themes shipped with Linux desktops,
/// including Adwaita, ship a dark variant keyed off exactly this property) —
/// setting it is a real, runtime-effective style change, not a cosmetic
/// no-op, and unlike the header-bar/CSD decision itself it can be changed at
/// any time after the window already exists, so no new startup-ordering
/// dependency on Dart's own settings load is needed on the native side.
/// "Light"/"System" both mean "don't force dark" (`FALSE`) — "System" is not
/// a live follow of the desktop's own light/dark switch (GTK3 has no public,
/// portable API for that BareChat could poll), it just means "no override",
/// consistent with how most native GTK3 apps' own dark-mode toggles work
/// (forcing *light* against a dark system theme is not a thing GTK3 supports
/// either).
/// END_WINDOW_THEME
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class WindowTheme {
  static const MethodChannel _channel = MethodChannel(
    'im.barechat/window_theme',
  );

  /// Applies [mode] ('system' | 'light' | 'dark') to the native GTK window
  /// chrome. No-op on every platform other than Linux (no such channel is
  /// registered anywhere else) and swallows any failure — this must never be
  /// able to crash startup or a settings-page interaction just because the
  /// native handler is missing (e.g. an older bundle) or the platform
  /// channel throws in a test harness. Gated on [defaultTargetPlatform]
  /// (not dart:io's `Platform.isLinux`) so tests can simulate every
  /// platform via `debugDefaultTargetPlatformOverride`, the same convention
  /// ScreenSecurity.apply already uses for its own platform-gated channel.
  static Future<void> apply(String mode) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.linux) return;
    try {
      await _channel.invokeMethod<void>('setPreferDark', mode == 'dark');
    } catch (_) {
      // Best-effort only — see class doc.
    }
  }
}
