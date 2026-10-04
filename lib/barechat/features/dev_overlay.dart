// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Whether the accessibility overlay — the red accessibility FAB and the DEBUG
/// ribbon the `accessibility_tools` package draws over the app — may be shown at
/// all.
///
/// It was gated on `kDebugMode` alone, which is wrong for the UX audit: audit
/// captures are taken from debug builds precisely because they need the capture
/// switch, and the overlay then sits in the frame on top of the composer and the
/// send button, so the very screens the audit measures are obscured by a
/// developer tool.
///
/// The switch is a build property. On Android it is the gradle property
/// `-Pbarechat.devOverlay=false`, read into `BuildConfig.DEV_OVERLAY_ALLOWED`,
/// handed to Dart over the security channel, with the release build type
/// pinning the underlying constant to a literal `false` so no property can put
/// the overlay into a shipped build.
///
/// Everywhere else it is the Dart compile-time constant
/// `--dart-define=barechat.devOverlay=false`, read by `bool.fromEnvironment`
/// below. Android needs the gradle route because its release pinning lives in
/// the build type; the other platforms have no such place, and the audit takes
/// their captures from debug builds -- where `kDebugMode` is true, so before
/// this constant a Windows audit frame always carried the ribbon and there was
/// no way to turn it off. A compile-time define is the one mechanism that
/// reaches every platform from a single `flutter build` flag.
///
/// The two agree by construction: both default to "on in a debug build", and
/// both are pinned off for release -- here by the default of
/// `bool.fromEnvironment`, which is what a release build gets when no define is
/// passed.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';


/// Name of the compile-time switch, as passed to `flutter build`:
/// `--dart-define=barechat.devOverlay=false`.
const String kDevOverlayDefine = 'barechat.devOverlay';

/// What the switch was set to at compile time.
///
/// A define value is always a string, so "the build said nothing" is spelled
/// `unset` and resolved in [allowedByDefault]. The default matters: treating it
/// as true would put the overlay into a release build of any platform that
/// uses this path.
const String _rawDevOverlayDefine =
    String.fromEnvironment(kDevOverlayDefine, defaultValue: 'unset');

class DevOverlay {
  static const MethodChannel _channel = MethodChannel('im.barechat/security');

  /// Tri-state on purpose: `null` until the platform has answered, and a build
  /// that cannot answer (no handler, an older engine in a test) falls back to
  /// [allowedByDefault], which is the behaviour this class had before it
  /// existed.
  static bool? _allowed;

  /// The gate as something a widget can LISTEN to.
  ///
  /// [allowed] on its own is read once, when the app widget is built, and the
  /// platform's answer arrives after that — so a build told to keep the
  /// overlay off kept the ribbon on screen for the rest of the session: the
  /// value was right and nothing rebuilt. A listener is the whole difference
  /// between a value and a value the tree can hear change.
  static final ValueNotifier<bool> _listenable =
      ValueNotifier<bool>(allowedByDefault);

  /// The gate as a listenable, for the widgets that gate on it.
  static ValueListenable<bool> get listenable => _listenable;

  /// Test-only: forgets the cached answer so tests do not leak state through
  /// this static field.
  @visibleForTesting
  static void resetForTest() {
    _allowed = null;
    _listenable.value = allowedByDefault;
  }

  /// Ask the platform once and cache the answer. Cheap and idempotent; safe to
  /// call from `main` before the first frame.
  static Future<void> load() async {
    if (_allowed != null) return;

    // The compile-time switch is the answer on every platform. On Android the
    // gradle property below is the authority, because that is where the
    // release pinning lives, so ask the channel first there and fall through
    // to this when it cannot answer.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final flags = await _channel.invokeMapMethod<String, Object?>(
          'getBuildFlags',
        );
        final fromPlatform = flags?['devOverlayAllowed'];
        if (fromPlatform is bool) {
          _allowed = fromPlatform;
          _listenable.value = fromPlatform;
          return;
        }
      } on PlatformException catch (e) {
        // Falling through is the right behaviour and staying quiet about it is
        // not: a channel that cannot answer and a channel that answers
        // "no" look identical from the frame, and a capture that shows the
        // ribbon standing tells nobody which of the two happened. One line
        // here is what separates them in the next device measurement.
        debugPrint('DevOverlay: platform did not answer (${e.code}), '
            'using the compile-time default');
      } on MissingPluginException catch (e) {
        debugPrint('DevOverlay: no platform implementation here (${e.message}), '
            'using the compile-time default');
      }
    }
    _allowed = allowedByDefault;
    _listenable.value = _allowed!;
  }

  /// What a build that passed no switch gets: the overlay in a debug build and
  /// not in a release one, which is what this class did before the switch.
  static bool get allowedByDefault {
    const raw = _rawDevOverlayDefine;
    if (raw == 'true') return true;
    if (raw == 'false') return false;
    return kDebugMode;
  }

  /// Whether the overlay should be in the tree. Synchronous so a widget can read
  /// it during build; before [load] has answered this is [allowedByDefault], the
  /// pre-existing behaviour.
  static bool get allowed => _allowed ?? allowedByDefault;
}