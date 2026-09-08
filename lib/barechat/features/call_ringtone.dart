// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: Play/stop the incoming-call ringtone (REQ-CALL-002).
///
/// `assets/sounds/call.ogg` already shipped in the repo before this
/// session but nothing ever played it (grepped: zero references anywhere
/// in lib/) — real call signaling existing now (see call_usecase.dart)
/// finally gives it a caller. Kept as its own tiny wrapper (mirroring
/// `oled_theme.dart`/`screen_security.dart`'s one-file-per-concern style)
/// so main.dart's incoming-call wiring doesn't need to know about
/// audioplayers directly.
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

class CallRingtone {
  static final AudioPlayer _player = AudioPlayer();
  static bool _playing = false;

  /// Start looping the ringtone. No-op if already playing — safe to call
  /// repeatedly (e.g. from a lifecycle listener that fires more than once
  /// while still "ringing").
  static Future<void> start() async {
    if (_playing) return;
    _playing = true;
    try {
      await _player.setReleaseMode(ReleaseMode.loop);
      await _player.play(AssetSource('sounds/call.ogg'));
    } catch (e) {
      // Best-effort: a missing audio output (headless test, some desktop
      // configs) must never crash incoming-call handling.
      debugPrint('CallRingtone: failed to play: $e');
      _playing = false;
    }
  }

  static Future<void> stop() async {
    if (!_playing) return;
    _playing = false;
    try {
      await _player.stop();
    } catch (e) {
      debugPrint('CallRingtone: failed to stop: $e');
    }
  }
}
