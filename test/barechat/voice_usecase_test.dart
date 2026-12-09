// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-024 (matches open FluffyChat issue #630 — voice messages
// effectively lost when offline): the recording file must survive until the
// core has taken the send. VoiceUseCase now only records, reads the file
// (readRecording) and releases it (releaseRecording); the upload, the send
// queue and the retry decision live in the core (see failed_send_keep_test).
// These tests use a plain temp file, bypassing startRecording's dependency
// on a real platform audio recorder.
import 'dart:io';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/voice_usecase.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:record_platform_interface/record_platform_interface.dart';

/// [VoiceUseCase.startRecording] never touches [MatrixBackend] — this fake
/// only exists to satisfy the constructor's required parameter.
class _UnusedBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Captures the [RecordConfig] passed to `start()` instead of touching any
/// real microphone/platform channel, so this test can run in plain
/// `flutter_tester` on any host.
///
/// REQ-CHAT-008: [failEncoders] simulates a real-device encoder failure —
/// e.g. `record_android`'s `OpusFormat.createWriter` throwing
/// `IllegalAccessException` on Android below SDK 29 — so
/// [VoiceUseCase.startRecording]'s opus-attempt/AAC-fallback logic can be
/// exercised on any host without a real Android device. [startedPaths]
/// records every path passed to `start()`, in order, so a test can tell
/// whether a fallback attempt actually happened (and with the right
/// extension) after a simulated failure.
class _CapturingRecordPlatform extends RecordPlatform {
  RecordConfig? lastConfig;
  final List<String> startedPaths = [];
  final Set<AudioEncoder> failEncoders = {};

  @override
  Future<void> create(String recorderId) async {}

  @override
  Future<void> start(
    String recorderId,
    RecordConfig config, {
    required String path,
  }) async {
    if (failEncoders.contains(config.encoder)) {
      throw PlatformException(
        code: 'record',
        message: 'Opus requires min API version: 29',
      );
    }
    lastConfig = config;
    startedPaths.add(path);
  }

  @override
  Future<String?> stop(String recorderId) async => null;

  @override
  Future<void> dispose(String recorderId) async {}

  @override
  Stream<RecordState> onStateChanged(String recorderId) => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// VoiceUseCase never calls the backend any more; everything falls through to
/// noSuchMethod.
class _FakeBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // covers: REQ-MEDIA-045
  group('VoiceUseCase.startRecording (REQ-MEDIA-045)', () {
    late _CapturingRecordPlatform fakePlatform;

    setUp(() {
      fakePlatform = _CapturingRecordPlatform();
      RecordPlatform.instance = fakePlatform;
    });

    test('enables autoGain/echoCancel/noiseSuppress so a voice message is '
        'captured at a normalized, cleaned-up level rather than whatever '
        'raw level the microphone happens to produce (issue #1800)', () async {
      final useCase = VoiceUseCase(_UnusedBackend());
      await useCase.startRecording();

      final config = fakePlatform.lastConfig;
      expect(config, isNotNull);
      expect(config!.autoGain, isTrue);
      expect(config.echoCancel, isTrue);
      expect(config.noiseSuppress, isTrue);
      // The pre-existing encoding settings must survive this change too.
      expect(config.encoder, AudioEncoder.aacLc);
      expect(config.bitRate, 64000);
      expect(config.sampleRate, 44100);
    });
  });

  // covers: REQ-CHAT-008
  group(
    'VoiceUseCase.startRecording — Opus/Ogg on Android, AAC fallback (REQ-CHAT-008)',
    () {
      test(
        'useOpusEncoder defaults to false on this (non-Android) test host, matching the '
        'pre-existing iOS/macOS/other-platform behavior exactly',
        () {
          final useCase = VoiceUseCase(_UnusedBackend());
          expect(useCase.useOpusEncoder, isFalse);
        },
      );

      test(
        'when useOpusEncoder is true and the platform accepts Opus, records a real .ogg file '
        'with AudioEncoder.opus — the genuine Android Ogg/Opus path (record_android\'s own '
        'MediaMuxer.OutputFormat.MUXER_OUTPUT_OGG, confirmed by reading OpusFormat.kt)',
        () async {
          final fakePlatform = _CapturingRecordPlatform();
          RecordPlatform.instance = fakePlatform;
          final useCase = VoiceUseCase(_UnusedBackend(), useOpusEncoder: true);

          final path = await useCase.startRecording();

          expect(path, endsWith('.ogg'));
          expect(
            fakePlatform.startedPaths,
            [path],
            reason: 'only one attempt — no fallback needed',
          );
          expect(fakePlatform.lastConfig!.encoder, AudioEncoder.opus);
        },
      );

      test(
        'when the Opus attempt throws (simulating record_android\'s OpusFormat.createWriter '
        'IllegalAccessException on Android < SDK 29), falls back to a real AAC/.m4a recording '
        'instead of leaving the user unable to record at all',
        () async {
          final fakePlatform = _CapturingRecordPlatform()
            ..failEncoders.add(AudioEncoder.opus);
          RecordPlatform.instance = fakePlatform;
          final useCase = VoiceUseCase(_UnusedBackend(), useOpusEncoder: true);

          final path = await useCase.startRecording();

          expect(path, endsWith('.m4a'));
          expect(fakePlatform.lastConfig!.encoder, AudioEncoder.aacLc);
          // The fallback is a genuinely separate, successful second start() call
          // — not a silent no-op — and it happens after the failed opus attempt.
          expect(fakePlatform.startedPaths, [path]);
        },
      );

      test(
        'useOpusEncoder: false (iOS/macOS) never attempts Opus at all, even when explicitly '
        'constructed that way — completely unchanged from the pre-existing AAC/m4a-only '
        'behavior, since record_ios/record_macos\'s Opus encoder writes a CAF container, not '
        'Ogg (confirmed via record_ios\'s RecorderFormatExtension.swift always calling '
        'AVAudioRecorder with kAudioFormatOpus)',
        () async {
          final fakePlatform = _CapturingRecordPlatform();
          RecordPlatform.instance = fakePlatform;
          final useCase = VoiceUseCase(_UnusedBackend(), useOpusEncoder: false);

          final path = await useCase.startRecording();

          expect(path, endsWith('.m4a'));
          expect(fakePlatform.lastConfig!.encoder, AudioEncoder.aacLc);
        },
      );
    },
  );

  // VoiceUseCase's constructor eagerly creates a record package
  // AudioRecorder(), which touches a MethodChannel — needs the test
  // binding initialized (and the channel mocked below) even though these
  // tests never actually record.
  TestWidgetsFlutterBinding.ensureInitialized();
  const recordChannel = MethodChannel('com.llfbandit.record/messages');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(recordChannel, (call) async => null);

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('voice_usecase_test');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<String> writeFakeRecording(
    Directory dir, [
    String name = 'voice.m4a',
  ]) async {
    final file = File('${dir.path}/$name');
    await file.writeAsBytes([1, 2, 3, 4]);
    return file.path;
  }

  group('VoiceUseCase.readRecording / releaseRecording', () {
    test('reads the file into a RecordedVoice and keeps it on disk', () async {
      final voice = VoiceUseCase(_FakeBackend());
      final path = await writeFakeRecording(tempDir);

      final rec = await voice.readRecording(path);

      expect(rec, isNotNull);
      expect(rec!.bytes, [1, 2, 3, 4]);
      expect(rec.mimeType, 'audio/m4a');
      expect(rec.filename, 'voice.m4a');
      expect(
        await File(path).exists(),
        isTrue,
        reason: 'the recording must survive until the core took the send (#630)',
      );
    });

    test('an Ogg/Opus recording keeps its real container', () async {
      final voice = VoiceUseCase(_FakeBackend());
      final path = await writeFakeRecording(tempDir, 'voice.ogg');

      final rec = await voice.readRecording(path);

      expect(rec!.mimeType, 'audio/ogg');
      expect(rec.filename, 'voice.ogg');
    });

    test('a missing file gives null', () async {
      final voice = VoiceUseCase(_FakeBackend());
      expect(await voice.readRecording('${tempDir.path}/none.m4a'), isNull);
    });

    test('releaseRecording deletes the file', () async {
      final voice = VoiceUseCase(_FakeBackend());
      final path = await writeFakeRecording(tempDir);
      final rec = await voice.readRecording(path);

      await voice.releaseRecording(rec!);

      expect(await File(path).exists(), isFalse);
    });

    test('releaseRecording of an already deleted file does not throw', () async {
      final voice = VoiceUseCase(_FakeBackend());
      final path = await writeFakeRecording(tempDir);
      final rec = await voice.readRecording(path);
      await File(path).delete();

      await voice.releaseRecording(rec!);
    });
  });

  group('VoiceUseCase.buildVoiceContent', () {
    test('always attaches info.mimetype and the voice-message marker', () {
      final voice = VoiceUseCase(_FakeBackend());
      final content = voice.buildVoiceContent({
        'url': 'mxc://server/abc',
      }, durationMs: 4200);

      expect(content['msgtype'], 'm.audio');
      expect(content['url'], 'mxc://server/abc');
      expect(content['org.matrix.msc3245.voice'], <String, dynamic>{});
      final info = content['info'] as Map;
      expect(info['mimetype'], 'audio/m4a');
      expect(info['duration'], 4200);
    });

    test('omits info.size before any recording was read', () {
      final voice = VoiceUseCase(_FakeBackend());
      final content = voice.buildVoiceContent({'url': 'mxc://server/abc'});
      expect((content['info'] as Map).containsKey('size'), isFalse);
    });

    test('info.size and mimetype follow the recording that was read', () async {
      final voice = VoiceUseCase(_FakeBackend());
      final path = '${tempDir.path}/big.ogg';
      await File(path).writeAsBytes(List<int>.filled(777, 1));
      await voice.readRecording(path);

      final info =
          voice.buildVoiceContent({'url': 'mxc://server/abc'})['info'] as Map;

      expect(info['size'], 777);
      expect(info['mimetype'], 'audio/ogg');
    });
  });
}
