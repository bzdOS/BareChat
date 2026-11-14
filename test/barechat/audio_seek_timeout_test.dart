// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeGlobalAudioplayersPlatform
    extends GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}
  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}
  @override
  Future<void> emitGlobalLog(String message) async {}
  @override
  Future<void> emitGlobalError(String code, String message) async {}
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() =>
      const Stream<GlobalAudioEvent>.empty();
}

class _HangingSeekPlatform extends AudioplayersPlatformInterface {
  final List<String> calls = <String>[];
  final Map<String, StreamController<AudioEvent>> _events =
      <String, StreamController<AudioEvent>>{};
  bool hangSeek = true;
  Completer<void>? _pendingSeek;

  @override
  Future<void> create(String playerId) async {
    calls.add('create:$playerId');
    _events[playerId] ??= StreamController<AudioEvent>.broadcast();
  }

  @override
  Future<void> dispose(String playerId) async {
    calls.add('dispose:$playerId');
    await _events[playerId]?.close();
  }

  @override
  Stream<AudioEvent> getEventStream(String playerId) {
    _events.putIfAbsent(
      playerId,
      () => StreamController<AudioEvent>.broadcast(),
    );
    return _events[playerId]!.stream;
  }

  void emit(String playerId, AudioEvent event) {
    _events[playerId]?.add(event);
  }

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    calls.add('setSourceUrl:$playerId');
    emit(
      playerId,
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> resume(String playerId) async => calls.add('resume:$playerId');
  @override
  Future<void> pause(String playerId) async => calls.add('pause:$playerId');
  @override
  Future<void> stop(String playerId) async => calls.add('stop:$playerId');
  @override
  Future<void> release(String playerId) async => calls.add('release:$playerId');
  @override
  Future<void> setVolume(String playerId, double volume) async {}
  @override
  Future<void> setPlaybackRate(String playerId, double playbackRate) async {}
  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode releaseMode) async {}
  @override
  Future<void> setPlayerMode(String playerId, PlayerMode playerMode) async {}
  @override
  Future<void> setBalance(String playerId, double balance) async {}
  @override
  Future<void> setAudioContext(String playerId, AudioContext ctx) async {}
  @override
  Future<int?> getDuration(String playerId) async => 10000;
  @override
  Future<int?> getCurrentPosition(String playerId) async => 0;
  @override
  Future<void> setSourceBytes(
    String playerId,
    Uint8List bytes, {
    String? mimeType,
  }) async {}
  @override
  Future<void> emitLog(String playerId, String message) async {}
  @override
  Future<void> emitError(String playerId, String code, String message) async {}

  @override
  Future<void> seek(String playerId, Duration position) {
    calls.add('seek:$playerId:${position.inMilliseconds}');
    if (hangSeek) {
      _pendingSeek = Completer<void>();
      return _pendingSeek!.future; // never completes, no seekComplete event
    }
    emit(playerId, const AudioEvent(eventType: AudioEventType.seekComplete));
    return Future<void>.value();
  }
}

/// Mirrors the bounded-seek + recover behavior added in our
/// audio layer: a seek that never completes must fail with a structured error
/// within 5s, recreate the player, and allow a subsequent play to proceed on a
/// fresh (non-dead) seek future.
class _SeekGuard {
  _SeekGuard(this.platform);
  final _HangingSeekPlatform platform;
  AudioPlayer player = AudioPlayer(playerId: 'p1');
  final Duration timeout = const Duration(seconds: 5);
  Future<void>? _inFlight;

  Future<void> seek(Duration position) async {
    final seekFuture = player.seek(position);
    final wrapped = seekFuture.timeout(timeout);
    _inFlight = wrapped;
    try {
      await wrapped;
    } on TimeoutException {
      unawaited(seekFuture.catchError((_) {}));
      await _recover();
      throw TimeoutException('audio seek timed out', timeout);
    } finally {
      if (identical(_inFlight, wrapped)) _inFlight = null;
    }
  }

  Future<void> _recover() async {
    _inFlight = null;
    try {
      await player.release();
    } catch (_) {}
    try {
      await player.dispose();
    } catch (_) {}
    player = AudioPlayer(playerId: 'p2');
    await player.creatingCompleter.future;
  }

  Future<void> playOk() async {
    // after recreate, seek responds -> play path must not inherit dead future
    await player.setSourceUrl('https://example.invalid/a.ogg');
    await player.seek(const Duration(milliseconds: 1200));
    await player.resume();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'hanging seek -> structured timeout <=5s, recreate, repeated play ok',
    () async {
      final platform = _HangingSeekPlatform();
      final prev = AudioplayersPlatformInterface.instance;
      final prevGlobal = GlobalAudioplayersPlatformInterface.instance;
      final prevSeeking = AudioPlayer.seekingTimeout;
      AudioplayersPlatformInterface.instance = platform;
      GlobalAudioplayersPlatformInterface.instance =
          _FakeGlobalAudioplayersPlatform();
      addTearDown(() {
        AudioplayersPlatformInterface.instance = prev;
        GlobalAudioplayersPlatformInterface.instance = prevGlobal;
        AudioPlayer.seekingTimeout = prevSeeking;
      });
      // keep package-level seeking timeout large to prove OUR 5s bound wins
      AudioPlayer.seekingTimeout = const Duration(seconds: 30);

      final guard = _SeekGuard(platform);
      await guard.player.creatingCompleter.future;
      await guard.player.setSourceUrl('https://example.invalid/a.ogg');

      final sw = Stopwatch()..start();
      await expectLater(
        () => guard.seek(const Duration(seconds: 3)),
        throwsA(isA<TimeoutException>()),
      );
      sw.stop();
      expect(sw.elapsed, lessThan(const Duration(milliseconds: 6500)));

      // recreate happened: old player released/disposed, new player created
      expect(platform.calls.any((c) => c.startsWith('dispose:')), isTrue);
      expect(platform.calls.any((c) => c.startsWith('create:p2')), isTrue);

      // repeated play/seek goes on fresh player (no dead seek future)
      platform.hangSeek = false;
      await guard.playOk();
      expect(platform.calls.any((c) => c == 'seek:p2:1200'), isTrue);
      expect(platform.calls.any((c) => c == 'resume:p2'), isTrue);

      // ensure no late unhandled timeout from the 30s layer (give event loop a tick)
      await Future<void>.delayed(const Duration(milliseconds: 50));
    },
  );
}
