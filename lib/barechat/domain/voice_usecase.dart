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
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/features/temp_cleanup.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

class VoiceUseCase {
  final MatrixBackend _backend;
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

  /// REQ-CHAT-024 (matches open issue #630 — voice messages effectively
  /// lost when offline): the just-recorded file's path, kept around when
  /// [stopAndUpload] fails, instead of the previous behavior of deleting
  /// the recording unconditionally regardless of outcome. Null whenever
  /// there is no failed upload waiting to be retried/discarded.
  String? _lastFailedPath;
  String? get lastFailedPath => _lastFailedPath;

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

  VoiceUseCase(this._backend, {bool? useOpusEncoder})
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

  /// purpose: Stop recording and upload the audio file.
  ///
  /// Uploads via [MatrixBackend.uploadMediaForRoom] (not the plain
  /// [MatrixBackend.uploadMedia]) so a voice message into an encrypted room
  /// gets the same AES-CTR-256 encrypted-attachment treatment as
  /// image/video/file sends (ChatController.sendMedia) — voice notes are
  /// timeline media (m.audio) just like those, and were sharing the exact
  /// same plaintext-attachment gap before this fix.
  ///
  /// REQ-CHAT-024 (#630): on failure (offline, server error, or a thrown
  /// exception — [MatrixBackend.uploadMediaForRoom] isn't guaranteed to
  /// fail by returning null rather than throwing, and this used to have no
  /// try/catch at all), the recorded file is now kept on disk (see
  /// [lastFailedPath]) instead of being deleted unconditionally regardless
  /// of outcome — a caller can retry it via [retryUpload] once back
  /// online, or give up via [discardFailedRecording]. Before this, a
  /// failed upload meant the recording was gone with no way to recover it
  /// and no error surfaced to the caller at all.
  /// output: `{"url":...}` or `{"file":...}` (see [MatrixBackend.uploadMediaForRoom]), or null.
  Future<Map<String, dynamic>?> stopAndUpload(String roomId) async {
    if (_currentPath == null) return null;
    await _recorder.stop();
    final path = _currentPath!;
    _currentPath = null;
    return uploadPathForTesting(roomId, path);
  }

  /// REQ-CHAT-024 (#630): re-attempt uploading [lastFailedPath] (e.g. once
  /// network connectivity returns) — the file was deliberately kept on
  /// disk by [stopAndUpload] rather than deleted when the original upload
  /// failed. No-op (returns null) when there is nothing to retry.
  Future<Map<String, dynamic>?> retryUpload(String roomId) async {
    final path = _lastFailedPath;
    if (path == null) return null;
    return uploadPathForTesting(roomId, path);
  }

  /// REQ-CHAT-024: give up on the currently-failed recording and delete
  /// it — the explicit counterpart to [retryUpload], so a failed voice
  /// message doesn't linger on disk forever if the user chooses not to
  /// retry it.
  Future<void> discardFailedRecording() async {
    final path = _lastFailedPath;
    _lastFailedPath = null;
    if (path == null) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best-effort disk cleanup: [_lastFailedPath] is already cleared
      // above, so the user-visible "discard" already took effect either
      // way — a failure here just leaves an orphaned temp recording file
      // on disk.
    }
  }

  /// REQ-CHAT-024 (closing this ID's remaining voice gap): the
  /// explicit-[path] counterpart to [retryUpload] — `ChatController`
  /// (`sendVoiceMessage`/`retryVoiceSend`) stamps [lastFailedPath] onto its
  /// own specific optimistic bubble the moment a send fails, rather than
  /// trusting this single mutable slot to still refer to that bubble's
  /// file by the time the user actually taps Retry: a second voice
  /// recording that also fails before the first is retried/discarded would
  /// otherwise silently overwrite [lastFailedPath] out from under the
  /// first bubble's Retry action (the same class of clobbering
  /// REQ-CHAT-025 fixed for rapid-fire text sends). Identical underlying
  /// logic to [retryUpload] — just parameterized by [path] instead of
  /// always reading [lastFailedPath].
  Future<Map<String, dynamic>?> retryUploadAt(String roomId, String path) {
    return uploadPathForTesting(roomId, path);
  }

  /// REQ-CHAT-024: the explicit-[path] counterpart to
  /// [discardFailedRecording] — see [retryUploadAt]'s doc comment for why
  /// `ChatController` needs this instead of trusting [lastFailedPath] to
  /// still refer to one specific bubble's file. Clears [lastFailedPath]
  /// too, but only if it still happens to equal [path] (it may already
  /// have moved on to a different, more recent failure).
  Future<void> discardRecordingAt(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best-effort disk cleanup, same reasoning as
      // [discardFailedRecording] — [_lastFailedPath] is cleared below
      // regardless, so the discard already took effect from the user's
      // point of view.
    }
    if (_lastFailedPath == path) _lastFailedPath = null;
  }

  /// The actual upload-and-track-failure logic behind [stopAndUpload]/
  /// [retryUpload]/[retryUploadAt] — all three just resolve which path to
  /// use and delegate here. Public (not `_uploadPath`) and
  /// `@visibleForTesting` so tests can exercise the real success/failure/
  /// retry/discard behavior against a plain temp file and a fake
  /// [MatrixBackend], without going through [startRecording]'s dependency
  /// on a real platform audio recorder (unavailable/flaky in a headless
  /// test sandbox).
  ///
  /// REQ-CHAT-024 (closing this ID's remaining voice gap): clearing
  /// [_lastFailedPath] on success/missing-file is guarded on it still
  /// actually referring to THIS [path] — not unconditional as it used to
  /// be — so that resolving (or finding already-gone) one bubble's own
  /// [retryUploadAt] never wipes out a completely unrelated, still-pending
  /// failure's reference sitting in this single shared slot (e.g. a
  /// second voice recording that failed more recently). Setting it TO
  /// [path] on failure stays unconditional: that failure is always the
  /// most recent one, and every caller of this method
  /// ([stopAndUpload]/[retryUpload]/[retryUploadAt], via
  /// `ChatController._markVoiceFailed`) reads it back immediately
  /// afterward, before anything else could run.
  @visibleForTesting
  Future<Map<String, dynamic>?> uploadPathForTesting(
    String roomId,
    String path,
  ) async {
    final file = File(path);
    if (!await file.exists()) {
      if (_lastFailedPath == path) _lastFailedPath = null;
      return null;
    }
    // REQ-CHAT-008: the real container is whichever encoder
    // [startRecording] actually succeeded with, named onto the path's own
    // extension (`.ogg` for a genuine Android Opus/Ogg recording, `.m4a`
    // otherwise) — read back from the extension rather than a single fixed
    // literal, so the Content-Type/filename/`info.mimetype` a receiving
    // client sees always matches the real uploaded bytes.
    final isOgg = path.toLowerCase().endsWith('.ogg');
    final mimeType = isOgg ? 'audio/ogg' : 'audio/m4a';
    final filename = isOgg ? 'voice.ogg' : 'voice.m4a';
    try {
      final bytes = await file.readAsBytes();
      final media = await _backend.uploadMediaForRoom(
        roomId,
        bytes,
        mimeType,
        filename: filename,
      );
      if (media == null) {
        _lastFailedPath = path;
        return null;
      }
      if (_lastFailedPath == path) _lastFailedPath = null;
      _lastUploadedSize = bytes.length;
      _lastUploadedMimeType = mimeType;
      // Best-effort cleanup of the now-uploaded temp recording — the upload
      // itself already succeeded (media != null, above), so a failure here
      // just leaves a stray temp file behind; it never affects whether the
      // voice message actually sends.
      try {
        await file.delete();
      } catch (_) {}
      await TempCleanup.pruneVoiceTemp(Directory.systemTemp);
      return media;
    } catch (_) {
      _lastFailedPath = path;
      return null;
    }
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

  /// purpose: Send a voice message to a room.
  /// [media] is [stopAndUpload]'s result: `{"url":...}` or `{"file":...}`.
  ///
  /// REQ-CHAT-008 (issues #3244/#603/#612 — other Matrix clients, notably
  /// Element, only draw a dedicated voice-message bubble instead of a
  /// generic audio-file row when they recognize the event as one): this
  /// used to send `info` only when a caller happened to pass [durationMs]
  /// at all (chat_view.dart's own caller never did), and even then it never
  /// included `mimetype`/`size` — so a receiving client had no reliable way
  /// to know this was audio at all short of guessing from the mxc URL.
  /// `info.mimetype` now always matches the real upload's Content-Type
  /// ([_lastUploadedMimeType] — `audio/ogg` on Android when the Opus/Ogg
  /// attempt in [startRecording] succeeded, `audio/m4a` otherwise; see
  /// [useOpusEncoder]'s doc comment for the remaining iOS/macOS platform
  /// constraint that keeps those on AAC/m4a), and `info.size` is filled in
  /// from [_lastUploadedSize] whenever this content came from a real
  /// [stopAndUpload]/[retryUpload] call. The new
  /// `org.matrix.msc3245.voice` marker (an intentionally-empty
  /// object per the MSC) is the actual signal spec-aware clients look for
  /// to render the voice-message UI at all.
  /// No `org.matrix.msc1767.audio` waveform is attached: computing one
  /// needs real PCM-level analysis of the recording, which this app has no
  /// library for — honestly left out rather than fabricated as a flat/fake
  /// waveform.
  Future<String?> sendVoice(
    String roomId,
    Map<String, dynamic> media, {
    int? durationMs,
    String? sendToken,
  }) async {
    final content = buildVoiceContent(media, durationMs: durationMs);
    // REQ-MEDIA-075: [sendToken] lets cancelSend abort the send before the
    // event exists on the server.
    return _backend.sendMessage(roomId, jsonEncode(content),
        sendToken: sendToken);
  }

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
