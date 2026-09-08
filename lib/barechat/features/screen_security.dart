// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-THEME-017 (FC #2453): hide app content from the OS app-switcher /
/// recents preview. Flutter has no cross-platform API for this — Android's
/// mechanism is the FLAG_SECURE window flag (which also blocks screenshots
/// and screen recording as a side effect), applied here through a small
/// platform channel (see android/app/.../MainActivity.kt). iOS has no
/// equivalent flag; its mitigation (a blur shown for the moment the OS
/// snapshots the app while backgrounding) is implemented directly in
/// ios/Runner/AppDelegate.swift, reading the same persisted setting — this
/// class is a no-op there.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ScreenSecurity {
  static const MethodChannel _channel = MethodChannel('im.barechat/security');

  static bool? _lastApplied;

  /// Apply (or clear) the "hide from recents" flag. Safe to call on any
  /// platform/build — platforms without the channel (iOS/desktop/web)
  /// simply no-op. Cheap to call repeatedly: skips the platform call
  /// entirely when [hide] already matches the last-applied value.
  static Future<void> apply(bool hide) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (_lastApplied == hide) return;
    _lastApplied = hide;
    try {
      await _channel.invokeMethod<void>('setSecureFlag', hide);
    } catch (_) {
      // No native handler (e.g. running against an older/mocked engine in
      // tests) — nothing meaningful to recover, just don't crash startup.
      _lastApplied = null;
    }
  }

  /// Test-only: clears the last-applied cache so tests don't leak state
  /// into each other through this static field.
  @visibleForTesting
  static void resetForTest() => _lastApplied = null;
}
