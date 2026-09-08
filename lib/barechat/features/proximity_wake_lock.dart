// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-028: "screen turns off when the phone is held to the ear during
/// a voice call" — the standard, correct Android mechanism for this is NOT
/// reading the raw `TYPE_PROXIMITY` sensor and manually dimming/locking the
/// screen ourselves (that's the old, deprecated, unreliable pattern several
/// pre-Android-5 apps used); it's acquiring a
/// `PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK`, which lets the OS itself
/// own the sensor and blank/restore the screen consistently across devices.
/// Reached here through a small platform channel (see
/// android/app/.../MainActivity.kt's "im.barechat/proximity" handler),
/// mirroring exactly how [ScreenSecurity] (lib/barechat/features/screen_security.dart)
/// reaches Android's FLAG_SECURE for REQ-THEME-017. iOS has no equivalent
/// public API (the proximity-triggered screen-off during calls is handled
/// entirely by the OS for its own Phone/FaceTime UI and isn't exposed to
/// third-party apps at all) and desktop/web have no earpiece to speak of —
/// this class simply no-ops everywhere except Android.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ProximityWakeLock {
  static const MethodChannel _channel = MethodChannel('im.barechat/proximity');

  static bool? _lastApplied;

  /// Acquire (`true`) or release (`false`) the proximity screen-off wake
  /// lock. Safe to call on any platform/build — platforms without the
  /// channel (iOS/desktop/web) simply no-op, and devices/API levels that
  /// don't support `PROXIMITY_SCREEN_OFF_WAKE_LOCK` no-op natively too (see
  /// MainActivity.kt's `isWakeLockLevelSupported` check) rather than crash.
  /// Cheap to call repeatedly: skips the platform call entirely when
  /// [active] already matches the last-applied value.
  static Future<void> setActive(bool active) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (_lastApplied == active) return;
    _lastApplied = active;
    try {
      await _channel.invokeMethod<void>(
        active ? 'acquireProximityWakeLock' : 'releaseProximityWakeLock',
      );
    } catch (_) {
      // No native handler (e.g. running against an older/mocked engine in
      // tests) — nothing meaningful to recover, just don't crash the call.
      _lastApplied = null;
    }
  }

  /// Test-only: clears the last-applied cache so tests don't leak state
  /// into each other through this static field.
  @visibleForTesting
  static void resetForTest() => _lastApplied = null;
}
