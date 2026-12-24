// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CALL_USECASE
/// purpose: Real Matrix VoIP calls — actual `RTCPeerConnection`s and
/// `MediaStream`s via flutter_webrtc, signaled over real Matrix call events
/// (REQ-CALL-001/002/003, REQ-E2EE-006).
///
/// Flow (Matrix call signaling, over `barechat_send_call_event` /
/// `Room::send_raw` — see that FFI function's doc comment for why this is
/// real end-to-end-encrypted signaling in an encrypted room, not a plain
/// chat message):
///   1. Caller creates an `RTCPeerConnection` + local `MediaStream`
///      (mic/camera via `getUserMedia`, which triggers the OS permission
///      prompt), builds a real SDP offer, sends it as `m.call.invite`.
///   2. Callee's [SyncUseCase] notices the invite in its next poll (see
///      `BCRoom.newEvents`/`onCallSignal`) and surfaces it via
///      [onIncomingCall]. Accepting calls [answerCall], which creates its
///      own peer connection, sets the offer as the remote description,
///      builds a real SDP answer, sends `m.call.answer`.
///   3. Both sides trickle ICE candidates as `m.call.candidates` via
///      `RTCPeerConnection.onIceCandidate`; candidates that arrive before a
///      remote description is set are buffered and flushed once it is.
///   4. Either side sends `m.call.hangup` to end the call.
///
/// Known limitations:
///   - No call-waiting: an invite arriving while already in a call is
///     dropped rather than queued.
///   - Single-party only: no group-call SFU/MCU — see
///     `lib/barechat/ui/chat_view.dart`'s Jitsi handoff for group rooms
///     (REQ-CALL-003), which is a separate, simpler mechanism (an external
///     Jitsi Meet URL), not a native multi-party `RTCPeerConnection` mesh.
///   - Verified in this environment only up to real SDP offer/answer + ICE
///     candidate exchange over two real Matrix accounts (see
///     tool/e2e_server_check.dart) and `flutter analyze`/`flutter test`;
///     actual audio/video I/O was NOT verified against real microphones/
///     cameras/speakers (no such hardware in this sandbox) — see the final
///     report for exactly what was and wasn't exercised.
// END_CALL_USECASE
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/proximity_wake_lock.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Where an in-progress call is in its lifecycle — drives [BCCallScreen]'s UI.
enum CallLifecycle { idle, ringing, connecting, active, ended }

/// Represents a Matrix call in progress.
class MatrixCall {
  final String roomId;
  final String callId;
  final bool video;
  bool ended = false;

  MatrixCall({required this.roomId, required this.callId, this.video = false});
}

/// A still-live incoming `m.call.invite` from someone else, surfaced via
/// [CallUseCase.onIncomingCall] (REQ-CALL-002).
class IncomingCall {
  final String roomId;
  final String callId;
  final bool video;
  final String callerId;
  const IncomingCall({
    required this.roomId,
    required this.callId,
    required this.video,
    required this.callerId,
  });
}

class CallUseCase {
  /// App-wide singleton: a call (and its signaling subscription) must
  /// survive across navigation — e.g. an `m.call.answer` can arrive while
  /// the caller has navigated away from [BCCallScreen] momentarily, and an
  /// `m.call.invite` for a brand new incoming call can arrive at any time,
  /// not just while a call screen happens to be mounted. Every call site
  /// (`lib/config/routes.dart`, `lib/barechat/ui/chat_view.dart`) already
  /// does `CallUseCase(BareChatBackend().backend)`, so keeping that exact
  /// constructor call working — just returning the same instance every
  /// time — avoids touching those call sites.
  static CallUseCase? _instance;
  /// One per core: a switch of account brings another core, and the engine of
  /// the one left is put away.
  factory CallUseCase(MatrixBackend backend) {
    final old = _instance;
    if (old != null && identical(old._backend, backend)) return old;
    if (old != null) {
      unawaited(old._signalSub?.cancel());
      if (old._activeCall != null) unawaited(old._teardown(notifyEnded: true));
    }
    return _instance = CallUseCase._(backend);
  }

  /// The engine in use, if a call was ever possible in this run.
  static CallUseCase? get current => _instance;

  CallUseCase._(this._backend);

  /// Test-only seam: clears the singleton so a test gets a fresh instance
  /// bound to its own fake [MatrixBackend] instead of silently reusing
  /// whichever backend the first test in the file happened to construct
  /// one with. Mirrors [SyncUseCase.debugShowRoomNotification]'s rationale
  /// for a similar `@visibleForTesting` seam. Production code never calls
  /// this — the real app wants exactly one instance for its whole lifetime.
  @visibleForTesting
  static void resetForTesting() => _instance = null;

  final MatrixBackend _backend;
  StreamSubscription<BCCallSignal>? _signalSub;

  MatrixCall? _activeCall;
  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  bool _remoteDescriptionSet = false;
  final Map<String, List<RTCIceCandidate>> _pendingCandidates = {};
  final Map<String, BCCallSignal> _pendingInvites = {};

  /// Test-only seam so unit tests can force the audio-device probe to report
  /// no devices without depending on a headless media runtime. Production
  /// leaves this null and uses [flutter_webrtc]'s
  /// `navigator.mediaDevices.enumerateDevices()`.
  @visibleForTesting
  static Future<List<dynamic>> Function()? audioDevicesProbe;

  /// Real remote-party media, for [BCCallScreen] to render (video calls) or
  /// just leave attached (audio auto-plays once a stream is connected to a
  /// live peer connection — no separate "renderer" needed for audio-only).
  final ValueNotifier<MediaStream?> remoteStream = ValueNotifier(null);
  final ValueNotifier<MediaStream?> localStream = ValueNotifier(null);
  final ValueNotifier<CallLifecycle> lifecycle = ValueNotifier(
    CallLifecycle.idle,
  );

  /// Fired when a fresh, still-live `m.call.invite` from someone else
  /// arrives — wired (in `main.dart`) to navigate to
  /// `BCCallScreen(incoming: true, ...)` and play a ringtone.
  void Function(IncomingCall call)? onIncomingCall;

  /// Fired when the active call ends for any reason that didn't originate
  /// from this screen's own "End call" button (remote hangup, ICE failure)
  /// — lets [BCCallScreen] pop itself.
  void Function()? onCallEnded;

  /// The live backend to actually use for signaling: prefers
  /// [BareChatBackend]'s current backend (kept correct across account
  /// switches / re-login, which replace [BareChatBackend]'s internal
  /// backend instance without this singleton knowing) and falls back to
  /// the one injected at construction (so a unit test that never calls
  /// `BareChatBackend().init()` still works).
  MatrixBackend get _live {
    final bc = BareChatBackend();
    return bc.isInitialized ? bc.backend : _backend;
  }

  /// purpose: (Re-)subscribe to real call-signaling events. Idempotent —
  /// safe to call again after login/account-switch, when
  /// [BareChatBackend]'s underlying sync stream instance has changed (see
  /// `AppState.init()` and `AccountManager.switchTo()`, which both call
  /// this after (re-)initializing the backend).
  Future<void> init() async {
    await _signalSub?.cancel();
    _signalSub = BareChatBackend().onCallSignal.listen(
      _handleSignal,
      onError: (Object e) {
        // A dropped call-signal stream previously left no trace at all — a
        // maintainer investigating "calls stopped ringing/connecting after
        // some time" would have nothing to go on. This never surfaces to the
        // user directly: an incoming invite simply wouldn't arrive, which is
        // indistinguishable (from the UI) from no call happening.
        debugPrint('CallUseCase: onCallSignal stream error: $e');
      },
    );
  }

  /// REQ-CALL-003: ICE server configuration — a public STUN server plus,
  /// when configured (Settings → Calls), a user's own TURN server for
  /// firewall traversal. Exposed publicly (not just used internally) so it
  /// can be unit-tested without spinning up real WebRTC.
  Map<String, dynamic> get iceServersConfig {
    final app = AppState();
    final servers = <Map<String, dynamic>>[
      {'urls': 'stun:stun.l.google.com:19302'},
    ];
    final turnUrl = app.stringOf(SettingKeys.turnServerUrl);
    if (turnUrl.isNotEmpty) {
      final entry = <String, dynamic>{'urls': turnUrl};
      final user = app.stringOf(SettingKeys.turnServerUsername);
      final cred = app.stringOf(SettingKeys.turnServerCredential);
      if (user.isNotEmpty) entry['username'] = user;
      if (cred.isNotEmpty) entry['credential'] = cred;
      servers.add(entry);
    }
    return {'iceServers': servers};
  }

  Future<RTCPeerConnection> _newPeerConnection() async {
    final pc = await createPeerConnection(iceServersConfig, {
      'mandatory': {},
      'optional': [
        {'DtlsSrtpKeyAgreement': true},
      ],
    });
    pc.onIceCandidate = (RTCIceCandidate candidate) {
      final call = _activeCall;
      if (call == null ||
          candidate.candidate == null ||
          candidate.candidate!.isEmpty)
        return;
      unawaited(
        _live
            .sendCallEvent(
              call.roomId,
              'm.call.candidates',
              jsonEncode({
                'call_id': call.callId,
                'version': '1',
                'candidates': [candidate.toMap()],
              }),
            )
            .catchError((Object e) {
              debugPrint('CallUseCase: failed to send candidate: $e');
              return null;
            }),
      );
    };
    pc.onTrack = (RTCTrackEvent event) {
      if (event.streams.isNotEmpty) remoteStream.value = event.streams.first;
    };
    pc.onConnectionState = (RTCPeerConnectionState state) {
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          lifecycle.value = CallLifecycle.active;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          unawaited(_teardown(notifyEnded: true));
        default:
          break;
      }
    };
    return pc;
  }

  Future<MediaStream> _getLocalMedia({required bool video}) async {
    final stream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': video ? {'facingMode': 'user'} : false,
    });
    localStream.value = stream;
    return stream;
  }

  /// purpose: Place a real voice/video call to a room. Requests mic (and,
  /// for video, camera) permission via `getUserMedia`, creates a real SDP
  /// offer, sends it as `m.call.invite`.
  Future<void> startCall(String roomId, {bool video = false}) async {
    await _teardown(); // defensive: never stack two calls in this singleton
    final callId = _generateCallId();
    _activeCall = MatrixCall(roomId: roomId, callId: callId, video: video);
    lifecycle.value = CallLifecycle.connecting;
    try {
      // Guard before touching native audio code: if this machine has no audio
      // capture device, flutter_webRTC can crash the whole process inside
      // the native ADM initialisation (media/engine/adm_helpers.cc:
      // "Check failed 0==adm->Init"). Surface the absence as a normal
      // exception instead of a crash.
      final devices = audioDevicesProbe != null
          ? await audioDevicesProbe!()
          : await navigator.mediaDevices.enumerateDevices();
      final hasAudioInput =
          devices.any((device) => device.kind == 'audioinput');
      if (!hasAudioInput) {
        throw StateError('no audio input device available');
      }
      final pc = _pc = await _newPeerConnection();
      final stream = _localStream = await _getLocalMedia(video: video);
      for (final track in stream.getTracks()) {
        await pc.addTrack(track, stream);
      }

      final offer = await pc.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': video,
      });
      await pc.setLocalDescription(offer);

      await _live.sendCallEvent(
        roomId,
        'm.call.invite',
        jsonEncode({
          'call_id': callId,
          'version': '1',
          'lifetime': 60000,
          // Not a standard Matrix field, but harmless/ignored by clients that
          // don't know it — lets our own callee skip SDP-sniffing to tell a
          // voice call from a video one before the user answers.
          'video': video,
          'offer': {'type': offer.type, 'sdp': offer.sdp},
        }),
      );
    } catch (e) {
      // Never leave a half-started call behind; callers see the failure as
      // an exception / idle lifecycle rather than an isolated native crash.
      await _teardown();
      lifecycle.value = CallLifecycle.idle;
      debugPrint('CallUseCase.startCall failed: $e');
      rethrow;
    }
  }

  /// purpose: Answer an incoming call — sets the caller's offer as the
  /// remote description, creates a real SDP answer, sends `m.call.answer`.
  Future<void> answerCall(
    String roomId,
    String callId, {
    bool video = false,
  }) async {
    final invite = _pendingInvites.remove(callId);
    await _teardown();
    _activeCall = MatrixCall(roomId: roomId, callId: callId, video: video);
    lifecycle.value = CallLifecycle.connecting;

    try {
      final devices = audioDevicesProbe != null
          ? await audioDevicesProbe!()
          : await navigator.mediaDevices.enumerateDevices();
      if (!devices.any((device) => device.kind == 'audioinput')) {
        throw StateError('no audio input device available');
      }
      final pc = _pc = await _newPeerConnection();
      final stream = _localStream = await _getLocalMedia(video: video);
      for (final track in stream.getTracks()) {
        await pc.addTrack(track, stream);
      }

      final offer = invite?.content['offer'];
      if (offer is Map) {
        await pc.setRemoteDescription(
          RTCSessionDescription(
            offer['sdp']?.toString(),
            offer['type']?.toString() ?? 'offer',
          ),
        );
        _remoteDescriptionSet = true;
        await _flushPendingCandidates(callId);
      }

      final answer = await pc.createAnswer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': video,
      });
      await pc.setLocalDescription(answer);

      await _live.sendCallEvent(
        roomId,
        'm.call.answer',
        jsonEncode({
          'call_id': callId,
          'version': '1',
          'answer': {'type': answer.type, 'sdp': answer.sdp},
        }),
      );
      lifecycle.value = CallLifecycle.active;
    } catch (e) {
      await _teardown();
      lifecycle.value = CallLifecycle.idle;
      debugPrint('CallUseCase.answerCall failed: $e');
      rethrow;
    }
  }

  /// purpose: Mute/unmute the local microphone — flips the real audio
  /// track's `enabled` flag (no renegotiation needed).
  void setMuted(bool muted) {
    for (final t
        in _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      t.enabled = !muted;
    }
  }

  /// purpose: Turn the local camera on/off — flips the real video track's
  /// `enabled` flag. No-op if this call never requested a video track.
  void setCameraEnabled(bool enabled) {
    for (final t
        in _localStream?.getVideoTracks() ?? const <MediaStreamTrack>[]) {
      t.enabled = enabled;
    }
  }

  /// purpose: Route call audio through the speaker vs. earpiece (mobile).
  Future<void> setSpeakerphoneOn(bool on) async {
    try {
      await Helper.setSpeakerphoneOn(on);
    } catch (e) {
      // Not supported on this platform (e.g. desktop) — never crash the call.
      debugPrint('CallUseCase: setSpeakerphoneOn unsupported: $e');
    }
  }

  /// purpose: Acquire/release Android's real `PROXIMITY_SCREEN_OFF_WAKE_LOCK`
  /// for the "screen off near the ear during a voice call" half of
  /// REQ-PLAT-028 (see [ProximityWakeLock]'s header for why this — not raw
  /// sensor reads — is the correct mechanism). [BCCallScreen] decides *when*
  /// to call this (active voice call + earpiece routing), same split of
  /// responsibility as [setSpeakerphoneOn] above; this is just the thin
  /// platform-reaching half.
  Future<void> setProximityWakeLockActive(bool active) =>
      ProximityWakeLock.setActive(active);

  /// purpose: Hang up the active call, notifying the other party.
  Future<void> hangUp({String reason = 'user_hangup'}) async {
    final call = _activeCall;
    if (call == null) return;
    try {
      await _live.sendCallEvent(
        call.roomId,
        'm.call.hangup',
        jsonEncode({'call_id': call.callId, 'version': '1', 'reason': reason}),
      );
    } catch (e) {
      debugPrint('CallUseCase: failed to send hangup: $e');
    }
    call.ended = true;
    await _teardown();
  }

  /// purpose: Decline an incoming call before answering it — same wire
  /// event as [hangUp] (Matrix has no distinct universally-supported
  /// `m.call.reject`-before-answer convention across clients; a hangup with
  /// `reason: "reject"` sent before any answer is the interoperable choice
  /// Element and others also fall back to).
  Future<void> declineCall(String roomId, String callId) async {
    final wasPending = _pendingInvites.remove(callId) != null;
    if (wasPending && lifecycle.value == CallLifecycle.ringing) {
      lifecycle.value = CallLifecycle.idle;
    }
    try {
      await _live.sendCallEvent(
        roomId,
        'm.call.hangup',
        jsonEncode({'call_id': callId, 'version': '1', 'reason': 'reject'}),
      );
    } catch (e) {
      debugPrint('CallUseCase: failed to send decline: $e');
    }
  }

  /// Test-only seam onto the private signal-handling path (invite
  /// staleness/dedup filtering, hangup-of-pending-invite, ...), so it can
  /// be exercised without driving a real [BareChatBackend]/sync round trip
  /// — same rationale as [resetForTesting].
  @visibleForTesting
  void handleSignalForTesting(BCCallSignal sig) => _handleSignal(sig);

  void _handleSignal(BCCallSignal sig) {
    if (sig.senderId.isNotEmpty && sig.senderId == _live.userId) return;
    switch (sig.type) {
      case 'invite':
        _handleInvite(sig);
      case 'answer':
        unawaited(_handleAnswer(sig));
      case 'candidates':
        unawaited(_handleCandidates(sig));
      case 'hangup':
      case 'reject':
        _handleHangup(sig);
    }
  }

  void _handleInvite(BCCallSignal sig) {
    // No call-waiting yet: ignore a second invite while already in a call
    // OR already ringing with a different pending invite. (_activeCall is
    // only set once startCall()/answerCall() actually creates a peer
    // connection — a fresh, not-yet-answered invite only ever lives in
    // _pendingInvites, so checking _activeCall alone would let an
    // unbounded number of simultaneous "incoming call" prompts stack up.)
    if (_activeCall != null || _pendingInvites.isNotEmpty) return;
    // Ignore stale invites — e.g. a fresh login's very first sync can
    // include recent timeline events from before this process ever
    // started. Matrix's own m.call.invite `lifetime` field (ms, default
    // 30s) is exactly "how long this invite is valid for".
    final lifetimeMs = (sig.content['lifetime'] as num?)?.toInt() ?? 30000;
    final ageMs = DateTime.now().millisecondsSinceEpoch - sig.originServerTs;
    if (sig.originServerTs > 0 && (ageMs > lifetimeMs || ageMs < -5000)) return;
    final video = sig.content['video'] == true;
    _pendingInvites[sig.callId] = sig;
    lifecycle.value = CallLifecycle.ringing;
    onIncomingCall?.call(
      IncomingCall(
        roomId: sig.roomId,
        callId: sig.callId,
        video: video,
        callerId: sig.senderId,
      ),
    );
  }

  Future<void> _handleAnswer(BCCallSignal sig) async {
    final call = _activeCall;
    final pc = _pc;
    if (call == null || pc == null || call.callId != sig.callId) return;
    final answer = sig.content['answer'];
    if (answer is! Map) return;
    await pc.setRemoteDescription(
      RTCSessionDescription(
        answer['sdp']?.toString(),
        answer['type']?.toString() ?? 'answer',
      ),
    );
    _remoteDescriptionSet = true;
    await _flushPendingCandidates(sig.callId);
    lifecycle.value = CallLifecycle.active;
  }

  Future<void> _handleCandidates(BCCallSignal sig) async {
    final raw = sig.content['candidates'];
    if (raw is! List) return;
    final candidates = raw
        .whereType<Map>()
        .map(
          (c) => RTCIceCandidate(
            c['candidate']?.toString(),
            c['sdpMid']?.toString(),
            (c['sdpMLineIndex'] as num?)?.toInt(),
          ),
        )
        .toList();
    _pendingCandidates.putIfAbsent(sig.callId, () => []).addAll(candidates);
    await _flushPendingCandidates(sig.callId);
  }

  Future<void> _flushPendingCandidates(String callId) async {
    final pc = _pc;
    if (pc == null || _activeCall?.callId != callId || !_remoteDescriptionSet)
      return;
    final queued = _pendingCandidates.remove(callId);
    if (queued == null) return;
    for (final c in queued) {
      try {
        await pc.addCandidate(c);
      } catch (e) {
        debugPrint('CallUseCase: failed to add ICE candidate: $e');
      }
    }
  }

  void _handleHangup(BCCallSignal sig) {
    final isPendingInvite = _pendingInvites.remove(sig.callId) != null;
    if (_activeCall?.callId == sig.callId) {
      unawaited(_teardown(notifyEnded: true));
    } else if (isPendingInvite && lifecycle.value == CallLifecycle.ringing) {
      lifecycle.value = CallLifecycle.idle;
      onCallEnded?.call();
    }
  }

  Future<void> _teardown({bool notifyEnded = false}) async {
    // Defensive release, independent of whether a BCCallScreen is even
    // mounted to run its own lifecycle-driven sync (e.g. a remote hangup
    // arriving while the user has navigated away): a call ending must never
    // leave the real OS wake lock held.
    unawaited(setProximityWakeLockActive(false));
    _remoteDescriptionSet = false;
    _pendingCandidates.clear();
    final pc = _pc;
    _pc = null;
    final stream = _localStream;
    _localStream = null;
    _activeCall = null;
    remoteStream.value = null;
    localStream.value = null;
    lifecycle.value = CallLifecycle.ended;
    try {
      for (final t in stream?.getTracks() ?? const <MediaStreamTrack>[]) {
        await t.stop();
      }
      await stream?.dispose();
    } catch (e) {
      debugPrint('CallUseCase: error stopping local stream: $e');
    }
    try {
      await pc?.close();
      await pc?.dispose();
    } catch (e) {
      debugPrint('CallUseCase: error closing peer connection: $e');
    }
    lifecycle.value = CallLifecycle.idle;
    if (notifyEnded) onCallEnded?.call();
  }

  String _generateCallId() {
    final ts = DateTime.now().millisecondsSinceEpoch;
    return 'call_${_live.userId ?? 'anon'}_$ts';
  }
}
