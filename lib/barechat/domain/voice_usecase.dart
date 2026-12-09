// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_VOICE_USECASE
/// purpose: Record, upload, send, and play voice messages.
///
/// Issues from FluffyChat:
///   #3244 — Voice messages can't be heard on iPhone (WhatsApp bridge)
///   #2901 — Enable recording on Linux desktop
///   #3125 — Listen to voice messages in-app on desktop
///   #3137 — Voice messages use Bluetooth SCO (narrowband)
///
/// Depends on: record package for recording.
// END_VOICE_USECASE
import 'dart:io';

import 'package:barechat/barechat/features/temp_cleanup.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

/// A finished recording: the bytes and the container they are in.
class RecordedVoice {
  final String path;
  final List<int> bytes;
  final String mimeType;
  final String filename;
  const RecordedVoice({
    required this.path,
    required this.bytes,
    required this.mimeType,
    required this.filename,
  });
}

class VoiceUseCase {
  final _recorder = AudioRecorder();
  String? _currentPath;

  /// REQ-CHAT-008: whether [startRecording] should attempt a real Ogg/Opus
  /// recording (`audio/ogg`, the format MSC1767/MSC3245 voice messages
  /// conventionally use) before falling back to AAC/m4a. Defaults to
  /// [Platform.isAndroid] — confirmed by reading the `record` package's own
  /// platform sources (not assumed from the public API alone):
  /// record_android's OpusFormat.kt calls
  /// `MediaMuxer.OutputFormat.MUXER_OUTPUT_OGG`, Android's own OS-level
  /// muxer, which genuinely produces a valid Ogg container (available SDK
  /// 29+; OpusFormat.kt itself throws `IllegalAccessException` below that,
  /// which [startRecording] catches and falls back on). record_ios/
  /// record_macos's Opus encoder, by contrast, always calls
  /// `AVAudioRecorder`/`AVAudioConverter` with `kAudioFormatOpus`
  /// (RecorderFormatExtension.swift) — Apple's Core Audio API only supports
  /// Opus inside a CAF container, never Ogg, regardless of file extension,
  /// so claiming `audio/ogg` there would be actively wrong (matches
  /// record_platform_interface's own `AudioEncoder.opus` doc comment: "SDK
  /// 11 on iOS (CAF format container)"). No newer `record`/
  /// `record_platform_interface` version changes this (re-checked against
  /// pub.dev's current `latest`, still 7.1.1/2.1.0 as of this pass).
  /// Overridable (constructor param) so tests can exercise the Android
  /// opus-attempt/AAC-fallback path on any host, not just a real Android
  /// device.
  @visibleForTesting
  bool useOpusEncoder;

  /// REQ-CHAT-008: the byte size of the most recently *successfully*
  /// uploaded recording, so [sendVoice] can attach a real `info.size` —
  /// previously the outgoing `m.audio` content never carried a size at all
  /// (or a mimetype — see [sendVoice]), which is one of several things
  /// other Matrix clients rely on to render a proper voice-message bubble
  /// instead of a generic/unsupported attachment.
  int? _lastUploadedSize;

  /// REQ-CHAT-008: the `info.mimetype` [buildVoiceContent] should attach —
  /// tracked separately from a hardcoded literal because a recording's real
  /// container now depends on which encoder [startRecording] actually
  /// succeeded with (`audio/ogg` on Android when the Opus/Ogg attempt
  /// succeeds, `audio/m4a` otherwise). Set from [uploadPathForTesting]'s own
  /// extension-based detection at the moment a recording is actually
  /// uploaded, so it always matches the real uploaded bytes rather than
  /// whatever [startRecording] most recently attempted (which may differ,
  /// e.g. when retrying an older failed recording made under a different
  /// encoder). Defaults to `audio/m4a` — the pre-existing behavior — for the
  /// local-echo case where nothing has been uploaded yet.
  String _lastUploadedMimeType = 'audio/m4a';

  // ignore: avoid_unused_constructor_parameters
  VoiceUseCase(MatrixBackend backend, {bool? useOpusEncoder})
    : useOpusEncoder = useOpusEncoder ?? (!kIsWeb && Platform.isAndroid);

  /// purpose: Start recording a voice message.
  /// output: path to temporary audio file.
  ///
  /// REQ-MEDIA-045 (issue #1800: quiet/distorted voice messages): the
  /// `record` package's platform backends (confirmed by reading
  /// record_android's AudioEffectsManager.kt and record_ios/record_macos's
  /// RecordConfig.swift, not assumed from the option names alone) wrap real
  /// platform audio-effect APIs — Android's AutomaticGainControl/
  /// NoiseSuppressor/AcousticEchoCanceler, and the iOS/macOS AVAudioSession
  /// equivalents — so turning these three on here actually normalizes the
  /// captured level and cuts background noise/echo at the OS layer, instead
  /// of recording at whatever raw level the microphone happens to produce.
  ///
  /// REQ-CHAT-008: when [useOpusEncoder] is true (real Android, by default —
  /// see its doc comment), this first attempts a genuine Ogg/Opus recording
  /// (`AudioEncoder.opus` to a `.ogg` path). On any real device below
  /// Android SDK 29, `record_android`'s own `OpusFormat.createWriter` throws
  /// (it needs `MediaMuxer.OutputFormat.MUXER_OUTPUT_OGG`, added in API 29)
  /// — that PlatformException surfaces through `_recorder.start()` and is
  /// caught here, falling back to the AAC/m4a path exactly as before rather
  /// than leaving the user unable to record at all. iOS/macOS never attempt
  /// this (see [useOpusEncoder]'s doc comment for why Opus there wouldn't
  /// actually be Ogg), so their behavior is completely unchanged.
  Future<String> startRecording() async {
    final dir = Directory.systemTemp;
    final ts = DateTime.now().millisecondsSinceEpoch;
    if (useOpusEncoder) {
      final oggPath = '${dir.path}/voice_$ts.ogg';
      try {
        await _recorder.start(
          const RecordConfig(
            encoder: AudioEncoder.opus,
            bitRate: 64000,
            sampleRate: 48000,
            autoGain: true,
            echoCancel: true,
            noiseSuppress: true,
          ),
          path: oggPath,
        );
        _currentPath = oggPath;
        return oggPath;
      } catch (_) {
        // Real-device Opus/Ogg failure (e.g. Android < SDK 29) — fall
        // through to the AAC/m4a path below instead of leaving recording
        // broken on older devices.
      }
    }
    final path = '${dir.path}/voice_$ts.m4a';
    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc, // широко поддерживается
        bitRate: 64000,
        sampleRate: 44100,
        autoGain: true,
        echoCancel: true,
        noiseSuppress: true,
      ),
      path: path,
    );
    _currentPath = path;
    return path;
  }

  /// purpose: Stop recording and hand the recording over for sending.
  ///
  /// The recording goes to the core as an ordinary attachment send
  /// ([MatrixBackend.sendMedia] with `isVoice`): the core stores the bytes,
  /// uploads them (encrypted in an encrypted room) and sends the event
  /// through its send queue. A failed voice message is therefore held by the
  /// core under its transaction id like any other failed send; this class
  /// keeps no failed-recording state and offers no retry of its own.
  /// output: the recorded bytes with their container's mimetype and filename
  /// (`audio/ogg` for a real Android Opus/Ogg recording, `audio/m4a`
  /// otherwise, read back from the path's extension so it always matches the
  /// real bytes), or null when nothing was recording or the file is gone.
  /// The temp file stays until [releaseRecording]: a send the core did not
  /// take must not lose the user's recording.
  Future<RecordedVoice?> stopRecording() async {
    if (_currentPath == null) return null;
    await _recorder.stop();
    final path = _currentPath!;
    _currentPath = null;
    return readRecording(path);
  }

  /// Reads the recording at [path] as a [RecordedVoice]; null when the file
  /// is missing or unreadable. Also the seam tests use instead of a real
  /// recorder.
  @visibleForTesting
  Future<RecordedVoice?> readRecording(String path) async {
    final file = File(path);
    try {
      if (!await file.exists()) return null;
      final isOgg = path.toLowerCase().endsWith('.ogg');
      final bytes = await file.readAsBytes();
      final mimeType = isOgg ? 'audio/ogg' : 'audio/m4a';
      _lastUploadedSize = bytes.length;
      _lastUploadedMimeType = mimeType;
      return RecordedVoice(
        path: path,
        bytes: bytes,
        mimeType: mimeType,
        filename: isOgg ? 'voice.ogg' : 'voice.m4a',
      );
    } catch (_) {
      return null;
    }
  }

  /// Deletes the temp recording once the core has taken the send (sent,
  /// queued, or failed-and-held: in every case the core holds the bytes) and
  /// prunes old voice temp files. Best-effort.
  Future<void> releaseRecording(RecordedVoice rec) async {
    try {
      final file = File(rec.path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
    await TempCleanup.pruneVoiceTemp(Directory.systemTemp);
  }

  /// purpose: Check if recording is supported on this platform.
  ///
  /// Linux and Windows record through the `record` package's own desktop
  /// backends (record_linux shells out to parecord piped into ffmpeg,
  /// record_windows is in pubspec.lock), so they belong here: the chat view
  /// passes onVoice on every platform, and a false gate here made the button
  /// claim no support while a working recorder sat behind it.
  bool get isSupported =>
      !kIsWeb &&
      (Platform.isAndroid ||
          Platform.isIOS ||
          Platform.isMacOS ||
          Platform.isLinux ||
          Platform.isWindows);

  /// REQ-CHAT-024 (closing this ID's remaining voice gap): the exact
  /// `m.audio` content shape [sendVoice] sends, pulled out into its own
  /// method (rather than inlined in [sendVoice] as before) so
  /// `ChatController.sendVoiceMessage`'s optimistic local echo — shown
  /// before this event has round-tripped through sync — can render the
  /// identical mimetype/size/duration/voice-message-marker fields right
  /// away, instead of a bare `media` map (just `url`/`file`, no `info` at
  /// all) that would only become a real voice-message bubble once a later
  /// reload replaced it with the server's own content. Pure given
  /// [_lastUploadedSize]'s current value, so [sendVoice] and a caller
  /// building the same local echo always agree on the exact shape.
  Map<String, dynamic> buildVoiceContent(
    Map<String, dynamic> media, {
    int? durationMs,
  }) {
    return {
      'body': 'Voice message',
      'msgtype': 'm.audio',
      ...media,
      'info': {
        'mimetype': _lastUploadedMimeType,
        'size': ?_lastUploadedSize,
        'duration': ?durationMs,
      },
      'org.matrix.msc3245.voice': <String, dynamic>{},
    };
  }

  void dispose() {
    _recorder.dispose();
  }
}
