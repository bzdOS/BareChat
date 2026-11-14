// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Debug-only registry of the live media players, so `ext.barechat.seek`
/// (and therefore `scripts/devctl.py seek`) can move playback to a chosen
/// position without synthesising touch coordinates on the progress bar.
///
/// ## Why a registry
///
/// The fullscreen video player ([BCVideoPreview]) and the voice-message bar
/// ([_AudioMessagePlayer]) each own their player controller as private state.
/// Semantics cannot help: Flutter's [Slider] exposes no
/// `SemanticsAction.setValue`, and the audio bar is an 80 px GestureDetector
/// whose only action is `tap` at an unaddressable local offset. Coordinate
/// swipes fail for a third reason — the video chrome auto-hides after a few
/// seconds (FC #1824), so by the time an `adb input swipe` lands, the seek
/// bar is already [IgnorePointer]'d. The only way to seek deterministically
/// is to call the controller's own seek API from inside the isolate, which
/// is exactly what a service extension can do.
///
/// ## Lifecycle
///
/// Players register in [initState] and unregister in [dispose]. Only one of
/// each kind is expected at a time (the fullscreen video player is a pushed
/// route; voice bars are short-lived widgets on a message bubble). If a
/// second one mounts it simply overwrites the slot — the newest is the one a
/// user would be interacting with.
///
/// ## Cost in release builds
///
/// None of the seek surface is reachable without a VM Service connection
/// (`kIntrospectionActive` gates [DevVmService.start]). The registry fields
/// themselves are always present but empty in production; holding a static
/// reference to a controller the widget already owns costs nothing extra.
library;

import 'package:flutter/foundation.dart';

/// One registered media player of either kind.
typedef SeekFn = Future<void> Function(Duration target);
typedef PositionFn = Duration? Function();

/// Process-wide slots for the audio and video players currently mounted.
///
/// Static, not a singleton class with instance state: there is deliberately
/// no way to "create" a second registry, and no async construction — the
/// seek extension must be callable the instant a player mounts.
class DevMediaSeek {
  DevMediaSeek._();

  /// Seek the mounted fullscreen video player, or null if none is open.
  static SeekFn? videoSeek;

  /// Current position of the mounted video player, or null.
  static PositionFn? videoPosition;

  /// Duration of the mounted video player, or null (still initializing).
  static PositionFn? videoDuration;

  /// Force the video chrome visible so a subsequent screenshot shows the
  /// seek bar at its new position. No-op on a player that has no chrome
  /// (audio has none to hide — its bar is always on the bubble).
  static void Function()? videoShowControls;

  /// Seek the currently-playing voice message, or null if none is active.
  static SeekFn? audioSeek;

  /// Current position of the voice message player, or null.
  static PositionFn? audioPosition;

  /// Duration of the voice message player, or null (still loading).
  static PositionFn? audioDuration;

  /// Opaque token identifying which audio bubble currently owns the slots.
  /// A chat view can have several voice bars mounted at once; only the
  /// newest registration is the seek target, and dispose must clear the
  /// slot only if it is still the owner — otherwise an older bubble
  /// unmounting would wipe a newer one's registration.
  static Object? audioOwner;

  /// Which slots are currently filled, for the seek extension's error text.
  static Map<String, bool> available() => <String, bool>{
    'video': videoSeek != null,
    'audio': audioSeek != null,
  };

  /// Test-only: wipe every slot. Real players clean up in [dispose].
  @visibleForTesting
  static void resetForTest() {
    videoSeek = null;
    videoPosition = null;
    videoDuration = null;
    videoShowControls = null;
    audioSeek = null;
    audioPosition = null;
    audioDuration = null;
    audioOwner = null;
  }
}
