// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LONG_PRESS_TIMEOUT
/// purpose: Read the system-configured long-press delay on Android
/// (REQ-PLAT-020) so BareChat's own long-press gestures (message/room
/// context menus) wait for the same delay a user configured in Android's
/// accessibility settings ("Touch and hold delay",
/// `Settings.Secure.LONG_PRESS_TIMEOUT`) instead of Flutter's hardcoded
/// 500ms (`kLongPressTimeout`) — Flutter's own gesture recognizers never
/// read this platform setting.
/// intent: `android.view.ViewConfiguration.getLongPressTimeout()` already
/// resolves that system setting (falling back to the platform default when
/// unset); MainActivity.kt's `im.barechat/long_press_timeout` channel
/// exposes that same value to Dart.
/// END_LONG_PRESS_TIMEOUT
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/services.dart';

/// Warmed once at app startup via [init]; [duration] is synchronous (so it
/// can be read directly inside a [LongPressGestureRecognizer] factory),
/// returning Flutter's own default until the platform channel round trip
/// completes, and unconditionally on any platform other than Android
/// (iOS/desktop have no equivalent per-app-readable system setting).
class SystemLongPress {
  SystemLongPress._();

  static const _channel = MethodChannel('im.barechat/long_press_timeout');
  static Duration _duration = kLongPressTimeout;

  /// The delay a long-press gesture should wait before firing.
  static Duration get duration => _duration;

  /// Test-only escape hatch back to Flutter's own default.
  static void resetForTest() => _duration = kLongPressTimeout;

  static Future<void> init() async {
    if (!Platform.isAndroid) return;
    await fetchAndApply();
  }

  /// The actual channel round trip + parsing, split out from [init] so a
  /// test can exercise it directly without needing to fake
  /// `Platform.isAndroid` (which is a real OS check, not overridable from
  /// Dart) — [init] itself is exercised for real on Android by every app
  /// run; this covers the parsing/fallback logic on any host.
  @visibleForTesting
  static Future<void> fetchAndApply() async {
    try {
      final ms = await _channel.invokeMethod<int>('getLongPressTimeout');
      if (ms != null && ms > 0) {
        _duration = Duration(milliseconds: ms);
      }
    } catch (_) {
      // No channel handler (e.g. running under `flutter test`, or a
      // pre-this-change engine), or the platform call itself failed — keep
      // the current duration rather than block/crash startup over a
      // best-effort accessibility read.
    }
  }
}
