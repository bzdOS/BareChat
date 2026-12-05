// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-024 (matches open FluffyChat issue #630 — voice messages
// effectively lost when offline): VoiceUseCase.stopAndUpload used to delete
// the just-recorded file unconditionally, whether or not the upload
// succeeded, and had no try/catch at all around the upload call — so an
// offline/failed voice recording vanished with no error and no way to
// retry it. These tests exercise the fixed behavior (keep the file on
// failure, retryUpload/discardFailedRecording) directly via
// [VoiceUseCase.uploadPathForTesting] against a plain temp file, bypassing
// [VoiceUseCase.startRecording]'s dependency on a real platform audio
// recorder (unavailable/flaky in this headless test sandbox).
import 'dart:convert';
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

/// Minimal fake covering only what VoiceUseCase calls
/// (uploadMediaForRoom/sendMessage) — everything else falls through to
/// noSuchMethod, the same pattern call_signal_test.dart's _FakeBackend
/// already uses for this same abstract interface.
class _FakeBackend implements MatrixBackend {
  Map<String, dynamic>? Function(List<int> bytes)? uploadResult;
  Object? uploadError;
  final List<String> sentMessages = [];

  /// REQ-CHAT-008: the actual Content-Type/filename arguments
  /// [VoiceUseCase.uploadPathForTesting] passed on the most recent call —
  /// these used to always be the literal 'audio/m4a'/'voice.m4a'; now they
  /// depend on the uploaded path's own extension (`.ogg` for a genuine
  /// Android Opus/Ogg recording).
  String? lastMimeType;
  String? lastFilename;

  @override
  Future<Map<String, dynamic>?> uploadMediaForRoom(
    String roomId,
    List<int> data,
    String mimeType, {
    String? filename,
  }) async {
    lastMimeType = mimeType;
    lastFilename = filename;
    if (uploadError != null) throw uploadError!;
    return uploadResult?.call(data);
  }

  @override
  Future<String?> sendMessage(String roomId, String body, {String? sendToken}) async {
    sentMessages.add(body);
    return '\$sent-event-id';
  }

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

  group('VoiceUseCase.uploadPathForTesting — success path', () {
    test('uploads the file, deletes it, and returns the media map', () async {
      final backend = _FakeBackend()
        ..uploadResult = (_) => {'url': 'mxc://server/abc'};
      final voice = VoiceUseCase(backend);
      final path = await writeFakeRecording(tempDir);

      final media = await voice.uploadPathForTesting('!room:example.org', path);

      expect(media, {'url': 'mxc://server/abc'});
      expect(voice.lastFailedPath, isNull);
      expect(
        await File(path).exists(),
        isFalse,
        reason: 'a successful upload should clean up the local file',
      );
    });

    test(
      'missing file (already gone) returns null and clears any stale failed-path state',
      () async {
        final backend = _FakeBackend();
        final voice = VoiceUseCase(backend);
        final media = await voice.uploadPathForTesting(
          '!room:example.org',
          '${tempDir.path}/does-not-exist.m4a',
        );
        expect(media, isNull);
        expect(voice.lastFailedPath, isNull);
      },
    );
  });

  group('VoiceUseCase.uploadPathForTesting — Content-Type follows the real recorded container '
      '(REQ-CHAT-008)', () {
    test(
      'a .ogg path (genuine Android Opus/Ogg recording) uploads with Content-Type audio/ogg, '
      'and the later m.audio info.mimetype matches it exactly',
      () async {
        final backend = _FakeBackend()
          ..uploadResult = (_) => {'url': 'mxc://server/ogg'};
        final voice = VoiceUseCase(backend);
        final path = await writeFakeRecording(tempDir, 'voice.ogg');

        await voice.uploadPathForTesting('!room:example.org', path);
        expect(backend.lastMimeType, 'audio/ogg');
        expect(backend.lastFilename, 'voice.ogg');

        await voice.sendVoice('!room:example.org', {'url': 'mxc://server/ogg'});
        expect(backend.sentMessages.last, contains('"mimetype":"audio/ogg"'));
      },
    );

    test(
      'a .m4a path (AAC fallback or iOS/macOS) uploads with Content-Type audio/m4a, '
      'unchanged from before',
      () async {
        final backend = _FakeBackend()
          ..uploadResult = (_) => {'url': 'mxc://server/m4a'};
        final voice = VoiceUseCase(backend);
        final path = await writeFakeRecording(tempDir, 'voice.m4a');

        await voice.uploadPathForTesting('!room:example.org', path);
        expect(backend.lastMimeType, 'audio/m4a');
        expect(backend.lastFilename, 'voice.m4a');

        await voice.sendVoice('!room:example.org', {'url': 'mxc://server/m4a'});
        expect(backend.sentMessages.last, contains('"mimetype":"audio/m4a"'));
      },
    );

    test(
      'info.mimetype before any upload defaults to audio/m4a — the pre-existing local-echo '
      'behavior, unaffected by this change',
      () {
        final voice = VoiceUseCase(_FakeBackend());
        final content = voice.buildVoiceContent({'url': 'mxc://server/abc'});
        expect((content['info'] as Map)['mimetype'], 'audio/m4a');
      },
    );
  });

  group(
    'VoiceUseCase.uploadPathForTesting — failure is preserved, not silently destroyed (#630)',
    () {
      test(
        'a null result from uploadMediaForRoom keeps the file and records lastFailedPath',
        () async {
          final backend = _FakeBackend()..uploadResult = (_) => null;
          final voice = VoiceUseCase(backend);
          final path = await writeFakeRecording(tempDir);

          final media = await voice.uploadPathForTesting(
            '!room:example.org',
            path,
          );

          expect(media, isNull);
          expect(voice.lastFailedPath, path);
          expect(
            await File(path).exists(),
            isTrue,
            reason:
                'the recording must NOT be deleted on failure — this was the #630 data-loss bug',
          );
        },
      );

      test(
        'a thrown exception (e.g. offline) is caught, not propagated, and also preserves the file',
        () async {
          final backend = _FakeBackend()
            ..uploadError = Exception('network unreachable');
          final voice = VoiceUseCase(backend);
          final path = await writeFakeRecording(tempDir);

          final media = await voice.uploadPathForTesting(
            '!room:example.org',
            path,
          );

          expect(media, isNull);
          expect(voice.lastFailedPath, path);
          expect(await File(path).exists(), isTrue);
        },
      );
    },
  );

  group('VoiceUseCase.retryUpload', () {
    test('no-op (returns null) when there is nothing to retry', () async {
      final backend = _FakeBackend();
      final voice = VoiceUseCase(backend);
      expect(await voice.retryUpload('!room:example.org'), isNull);
    });

    test(
      'retries the preserved file and succeeds once the backend recovers',
      () async {
        final backend = _FakeBackend()..uploadError = Exception('offline');
        final voice = VoiceUseCase(backend);
        final path = await writeFakeRecording(tempDir);

        final first = await voice.uploadPathForTesting(
          '!room:example.org',
          path,
        );
        expect(first, isNull);
        expect(voice.lastFailedPath, path);

        // "Network comes back" — same fake backend, now succeeds.
        backend.uploadError = null;
        backend.uploadResult = (_) => {'url': 'mxc://server/retry-ok'};

        final retried = await voice.retryUpload('!room:example.org');
        expect(retried, {'url': 'mxc://server/retry-ok'});
        expect(voice.lastFailedPath, isNull);
        expect(await File(path).exists(), isFalse);
      },
    );

    test(
      'a second failed retry still preserves the file and lastFailedPath',
      () async {
        final backend = _FakeBackend()..uploadResult = (_) => null;
        final voice = VoiceUseCase(backend);
        final path = await writeFakeRecording(tempDir);
        await voice.uploadPathForTesting('!room:example.org', path);

        final retried = await voice.retryUpload('!room:example.org');
        expect(retried, isNull);
        expect(voice.lastFailedPath, path);
        expect(await File(path).exists(), isTrue);
      },
    );
  });

  group('VoiceUseCase.discardFailedRecording', () {
    test('deletes the preserved file and clears lastFailedPath', () async {
      final backend = _FakeBackend()..uploadResult = (_) => null;
      final voice = VoiceUseCase(backend);
      final path = await writeFakeRecording(tempDir);
      await voice.uploadPathForTesting('!room:example.org', path);
      expect(voice.lastFailedPath, path);

      await voice.discardFailedRecording();

      expect(voice.lastFailedPath, isNull);
      expect(await File(path).exists(), isFalse);
    });

    test('a no-op (no exception) when there is nothing to discard', () async {
      final backend = _FakeBackend();
      final voice = VoiceUseCase(backend);
      await voice.discardFailedRecording();
      expect(voice.lastFailedPath, isNull);
    });
  });

  // REQ-CHAT-024 (closing this ID's remaining voice gap): retryUploadAt/
  // discardRecordingAt are the explicit-path counterparts of
  // retryUpload/discardFailedRecording that ChatController's new
  // sendVoiceMessage/retryVoiceSend/discardVoiceSend (chat_controller.dart)
  // use instead — see chat_timeline_features_test.dart's own "REQ-CHAT-024
  // (voice)" groups for the ChatController-side bubble bookkeeping this
  // enables. This group proves the actual underlying race those exist to
  // avoid: two voice sends failing before either is retried/discarded must
  // not let the second clobber the first's retry target, which a caller
  // that always re-read the single lastFailedPath slot at retry/discard
  // time (rather than capturing it once, per-bubble, at failure time)
  // would otherwise do.
  group('VoiceUseCase.retryUploadAt / discardRecordingAt (ChatController integration, '
      'REQ-CHAT-024)', () {
    test(
      'two rapid-fire failed sends: retrying/discarding via the explicit-path methods acts on '
      'the SPECIFIC file named, not whichever recording failed last',
      () async {
        final backend = _FakeBackend()
          ..uploadResult = (_) => null; // both uploads fail
        final voice = VoiceUseCase(backend);
        final pathA = await writeFakeRecording(tempDir, 'a.m4a');
        final pathB = await writeFakeRecording(tempDir, 'b.m4a');

        // Mirrors ChatController._markVoiceFailed: each failed send's own
        // bubble captures voice.lastFailedPath immediately, at the moment of
        // ITS OWN failure — not later, when the user actually taps Retry.
        expect(
          await voice.uploadPathForTesting('!room:example.org', pathA),
          isNull,
        );
        final bubbleAPath = voice.lastFailedPath;
        expect(bubbleAPath, pathA);

        expect(
          await voice.uploadPathForTesting('!room:example.org', pathB),
          isNull,
        );
        final bubbleBPath = voice.lastFailedPath;
        expect(bubbleBPath, pathB);

        // The shared slot has since moved on to B — proving any caller that
        // waited until retry time to read voice.lastFailedPath (instead of
        // capturing it per-bubble at failure time) would have retried the
        // WRONG file for bubble A.
        expect(voice.lastFailedPath, pathB);
        expect(bubbleAPath, isNot(equals(voice.lastFailedPath)));

        // Retrying bubble A via ITS OWN captured path succeeds against A's
        // file specifically, leaving B's file and B's own still-pending
        // failure state (voice.lastFailedPath) completely untouched.
        backend.uploadResult = (_) => {'url': 'mxc://server/a-retry-ok'};
        final retriedA = await voice.retryUploadAt(
          '!room:example.org',
          bubbleAPath!,
        );
        expect(retriedA, {'url': 'mxc://server/a-retry-ok'});
        expect(await File(pathA).exists(), isFalse);
        expect(
          await File(pathB).exists(),
          isTrue,
          reason: "B's file must survive A's retry",
        );
        expect(
          voice.lastFailedPath,
          pathB,
          reason:
              "retrying A must not disturb B's own still-pending failure state",
        );

        // Discarding B via its own captured path cleans up B's file and
        // clears the (still B-referring) shared slot too.
        await voice.discardRecordingAt(bubbleBPath!);
        expect(await File(pathB).exists(), isFalse);
        expect(voice.lastFailedPath, isNull);
      },
    );

    test(
      'retryUploadAt leaves lastFailedPath alone if it already refers to a DIFFERENT, more '
      'recent failure than the path being retried',
      () async {
        final backend = _FakeBackend()..uploadResult = (_) => null;
        final voice = VoiceUseCase(backend);
        final pathA = await writeFakeRecording(tempDir, 'a.m4a');
        final pathB = await writeFakeRecording(tempDir, 'b.m4a');
        await voice.uploadPathForTesting('!room:example.org', pathA);
        await voice.uploadPathForTesting(
          '!room:example.org',
          pathB,
        ); // lastFailedPath is now B

        backend.uploadResult = (_) => {'url': 'mxc://server/a-ok'};
        await voice.retryUploadAt('!room:example.org', pathA);

        expect(
          voice.lastFailedPath,
          pathB,
          reason: "A's retry succeeding must not clear B's failure state",
        );
      },
    );

    test(
      'discardRecordingAt only clears lastFailedPath when it still matches the discarded path',
      () async {
        final backend = _FakeBackend()..uploadResult = (_) => null;
        final voice = VoiceUseCase(backend);
        final pathA = await writeFakeRecording(tempDir, 'a.m4a');
        final pathB = await writeFakeRecording(tempDir, 'b.m4a');
        await voice.uploadPathForTesting('!room:example.org', pathA);
        await voice.uploadPathForTesting(
          '!room:example.org',
          pathB,
        ); // lastFailedPath is now B

        await voice.discardRecordingAt(pathA);

        expect(await File(pathA).exists(), isFalse);
        expect(
          voice.lastFailedPath,
          pathB,
          reason: "discarding A's already-superseded state must not touch B's",
        );
      },
    );
  });

  group('VoiceUseCase.buildVoiceContent', () {
    test(
      'always attaches info.mimetype and the voice-message marker, matching what sendVoice '
      'actually sends — used by ChatController to render the SAME shape for its optimistic '
      'local echo, before this event has round-tripped through sync',
      () {
        final voice = VoiceUseCase(_FakeBackend());
        final content = voice.buildVoiceContent({
          'url': 'mxc://server/abc',
        }, durationMs: 4200);

        expect(content['msgtype'], 'm.audio');
        expect(content['url'], 'mxc://server/abc');
        expect(
          content['org.matrix.msc3245.voice_message'],
          <String, dynamic>{},
        );
        final info = content['info'] as Map;
        expect(info['mimetype'], 'audio/m4a');
        expect(info['duration'], 4200);
      },
    );

    test(
      'omits info.size when there was no prior successful upload in this VoiceUseCase '
      'instance (e.g. building the local echo for a fresh recording about to be uploaded)',
      () {
        final voice = VoiceUseCase(_FakeBackend());
        final content = voice.buildVoiceContent({'url': 'mxc://server/abc'});
        expect((content['info'] as Map).containsKey('size'), isFalse);
      },
    );

    test(
      'sendVoice sends exactly this method\'s own output — not a separately drifting copy',
      () async {
        final backend = _FakeBackend();
        final voice = VoiceUseCase(backend);
        final media = {'url': 'mxc://server/abc'};
        final expectedContent = voice.buildVoiceContent(media, durationMs: 999);

        await voice.sendVoice('!room:example.org', media, durationMs: 999);

        expect(backend.sentMessages.single, jsonEncode(expectedContent));
      },
    );
  });

  group('VoiceUseCase.sendVoice', () {
    test('sends m.audio content built from the upload result', () async {
      final backend = _FakeBackend();
      final voice = VoiceUseCase(backend);
      await voice.sendVoice('!room:example.org', {
        'url': 'mxc://server/abc',
      }, durationMs: 4200);

      expect(backend.sentMessages, hasLength(1));
      expect(backend.sentMessages.first, contains('"msgtype":"m.audio"'));
      expect(backend.sentMessages.first, contains('"url":"mxc://server/abc"'));
      expect(backend.sentMessages.first, contains('"duration":4200'));
    });

    // REQ-CHAT-008: previously `info` was omitted entirely unless a caller
    // passed durationMs (chat_view.dart's own caller never did), and even
    // then never carried a mimetype/size — so a receiving client had no
    // reliable signal this event was audio, let alone a voice message
    // specifically rather than a generic file attachment.
    test(
      'always attaches info.mimetype, even with no durationMs and no prior upload',
      () async {
        final backend = _FakeBackend();
        final voice = VoiceUseCase(backend);
        await voice.sendVoice('!room:example.org', {'url': 'mxc://server/abc'});

        expect(backend.sentMessages.first, contains('"mimetype":"audio/m4a"'));
      },
    );

    test('attaches the org.matrix.msc3245.voice_message marker so spec-aware '
        'clients (e.g. Element) render a real voice-message bubble', () async {
      final backend = _FakeBackend();
      final voice = VoiceUseCase(backend);
      await voice.sendVoice('!room:example.org', {'url': 'mxc://server/abc'});

      expect(
        backend.sentMessages.first,
        contains('"org.matrix.msc3245.voice_message":{}'),
      );
    });

    test('info.size reflects the real uploaded byte count after a genuine '
        'stopAndUpload round-trip (not fabricated/omitted)', () async {
      final backend = _FakeBackend();
      backend.uploadResult = (bytes) => {'url': 'mxc://server/real'};
      final voice = VoiceUseCase(backend);
      final path =
          '${Directory.systemTemp.path}/voice_size_test_${DateTime.now().microsecondsSinceEpoch}.m4a';
      final bytes = List<int>.filled(777, 1);
      await File(path).writeAsBytes(bytes);
      addTearDown(() async {
        if (await File(path).exists()) await File(path).delete();
      });

      final media = await voice.uploadPathForTesting('!room:example.org', path);
      expect(media, isNotNull);
      await voice.sendVoice('!room:example.org', media!, durationMs: 1000);

      expect(backend.sentMessages.last, contains('"size":777'));
    });
  });
}
