// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-THEME-028 (#56): once "Transparent navigation bar (Android)"
/// (`transparentNavBar`, requirements/settings.xml:108-109) is on, actually
/// request Android's edge-to-edge [SystemUiMode] so content is genuinely
/// drawn *behind* the transparent bar, rather than leaving a see-through
/// bar sitting over whatever the OS happens to composite there. This is
/// the piece the prior pass's own audit gap named explicitly: the color/
/// contrast half (lib/config/themes.dart's
/// `systemNavigationBarColor`/`systemNavigationBarContrastEnforced`, inside
/// `AppBarTheme.systemOverlayStyle`) was already real, but nothing in this
/// codebase called `SystemChrome.setEnabledSystemUIMode` at all.
///
/// Android-only, matching the setting's own "(Android)"-scoped label and
/// the same `defaultTargetPlatform`-gated convention
/// `ScreenSecurity.apply`/`WindowTheme.apply` already use for their own
/// platform-specific channels — `SystemUiMode` itself is an Android-only
/// concept (see Flutter's own system_chrome.dart: every mode's doc comment
/// only ever describes Android SDK-level availability; `edgeToEdge`'s does
/// too, and iOS's "similar fullscreen experience" callouts on the OTHER
/// modes never apply to `edgeToEdge`, which has no iOS analogue at all).
///
/// Honesty note found while implementing this (read directly from the
/// Flutter SDK actually vendored in this environment,
/// packages/flutter/lib/src/services/system_chrome.dart): this app's own
/// android/app/build.gradle.kts resolves `targetSdk` from Flutter's own
/// `FlutterExtension.kt` default, which is 36 (Android 16) in the Flutter
/// version this repo builds with. Per system_chrome.dart's own doc
/// comments on `setEnabledSystemUIMode`/`setSystemUIOverlayStyle`: "If your
/// app targets Android SDK 16 (API 36) or later, then your Flutter app
/// uses SystemUiMode.edgeToEdge by default on Android, and there is no way
/// to opt out" — so on THIS app's actual build, Android is already forced
/// edge-to-edge unconditionally by the engine itself, with or without this
/// call, and with or without `transparentNavBar` being on. Calling it
/// explicitly here is still real and worth doing: (1) it makes the app's
/// own intent explicit in code instead of silently relying on an implicit
/// engine default tied to a Gradle-resolved SDK constant nothing in this
/// repo pins directly, and (2) `setEnabledSystemUIMode` is documented as
/// safe/cheap to call repeatedly. The same doc comments also reveal a
/// second, previously-unstated nuance worth being honest about: at that
/// same API 36 default, "`SystemUiOverlayStyle.statusBarColor` and
/// `SystemUiOverlayStyle.systemNavigationBarColor` will not work" — so the
/// color/contrast half this requirement already shipped is itself inert
/// specifically on Android 16 devices, though it remains functional on
/// Android 15 and below (which this app's minSdk 24 still spans, i.e. the
/// large majority of devices in the field as of this writing). See this
/// requirement's audit entry (requirements/audit/ui_theme.xml,
/// REQ-THEME-028) for the full citation.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class EdgeToEdgeNavBar {
  static bool _alreadyRequested = false;

  /// Requests Android's edge-to-edge [SystemUiMode] when [enabled] is true.
  /// Purely additive: when [enabled] is false this returns immediately
  /// without touching the platform channel at all, so the setting's off
  /// state is byte-for-byte the same as before this feature existed. No-op
  /// on every platform other than Android. Cheap to call repeatedly: skips
  /// the platform call entirely once it's already been requested once in
  /// this process (there is nothing to "undo" back to — see the class doc
  /// for why this app's Android build is edge-to-edge regardless).
  static Future<void> apply(bool enabled) async {
    if (!enabled) return;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (_alreadyRequested) return;
    _alreadyRequested = true;
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // No native handler (e.g. running against a mocked engine in tests)
      // — nothing meaningful to recover, just don't crash startup or a
      // settings toggle. Same convention as ScreenSecurity.apply.
      _alreadyRequested = false;
    }
  }

  /// Test-only: clears the last-applied cache so tests don't leak state
  /// into each other through this static field.
  @visibleForTesting
  static void resetForTest() => _alreadyRequested = false;
}
