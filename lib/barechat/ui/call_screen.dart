// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CALL_SCREEN
/// purpose: VoIP call screen — accept, decline, end call, in-call controls.
/// Uses CallUseCase for real Matrix signaling + flutter_webrtc for real
/// audio/video media (REQ-CALL-001/002/003, REQ-E2EE-006).
// END_CALL_SCREEN
import 'dart:async';

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCCallScreen extends StatefulWidget {
  final String roomId;
  final String callId;
  final bool incoming;
  final bool video;
  final CallUseCase callUseCase;
  const BCCallScreen({
    super.key,
    required this.roomId,
    required this.callId,
    this.incoming = false,
    this.video = false,
    required this.callUseCase,
  });
  @override
  State<BCCallScreen> createState() => _BCCallScreenState();
}

class _BCCallScreenState extends State<BCCallScreen> {
  Timer? _timer;
  Duration _elapsed = Duration.zero;
  bool _muted = false;
  late bool _cameraOn;

  /// REQ-PLAT-028: defaults to on for a video call (you're looking at the
  /// screen, not holding it to your ear) and off — earpiece — for a voice
  /// call, matching standard phone-call UX (FaceTime/WhatsApp do the same).
  /// Previously hardcoded `true` regardless of call type, and never synced
  /// to the platform at all on mount — only a manual tap of the Speaker
  /// button ever called [CallUseCase.setSpeakerphoneOn], so the real audio
  /// route silently disagreed with what this icon claimed until the user
  /// toggled it (once, coincidentally "fixing" it, or twice, actively
  /// breaking it) themselves.
  late bool _speakerOn;

  /// True once this side has actually joined the call (immediately for an
  /// outgoing call; only after the user taps "Accept" for an incoming one).
  bool _answered = false;
  bool _renderersReady = false;

  final _localRenderer = RTCVideoRenderer();
  final _remoteRenderer = RTCVideoRenderer();

  @override
  void initState() {
    super.initState();
    _cameraOn = widget.video;
    _speakerOn = widget.video;
    // Sync the real platform audio route to that default immediately,
    // rather than leaving it undefined until the user manually touches the
    // Speaker button — safe to do before the call is answered too, since
    // this only affects in-call audio routing, not the separate ringtone
    // notification channel.
    unawaited(widget.callUseCase.setSpeakerphoneOn(_speakerOn));
    unawaited(_initRenderers());
    widget.callUseCase
      ..onCallEnded = _handleCallEnded
      ..remoteStream.addListener(_onRemoteStreamChanged)
      ..localStream.addListener(_onLocalStreamChanged)
      ..lifecycle.addListener(_onLifecycleChanged);
    if (!widget.incoming) {
      _answered = true;
      unawaited(() async {
        try {
          await widget.callUseCase.startCall(
            widget.roomId,
            video: widget.video,
          );
        } catch (e) {
          debugPrint('Call start failed: $e');
          if (!mounted) return;
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text(L10n.of(context).callStartFailed)),
          );
          Navigator.of(context).pop();
        }
      }());
    }
  }

  Future<void> _initRenderers() async {
    await _localRenderer.initialize();
    await _remoteRenderer.initialize();
    if (!mounted) return;
    setState(() => _renderersReady = true);
    // Streams may already have arrived before renderers finished initializing.
    _onLocalStreamChanged();
    _onRemoteStreamChanged();
  }

  void _onRemoteStreamChanged() {
    if (!_renderersReady) return;
    _remoteRenderer.srcObject = widget.callUseCase.remoteStream.value;
    if (mounted) setState(() {});
  }

  void _onLocalStreamChanged() {
    if (!_renderersReady) return;
    _localRenderer.srcObject = widget.callUseCase.localStream.value;
    if (mounted) setState(() {});
  }

  void _onLifecycleChanged() {
    if (widget.callUseCase.lifecycle.value == CallLifecycle.active &&
        _timer == null) {
      if (mounted) setState(_startTimer);
    }
    _syncProximityWakeLock();
  }

  /// REQ-PLAT-028: acquire the real OS proximity screen-off wake lock while
  /// a connected voice call is routed through the earpiece — mirrors
  /// standard phone-call UX (FaceTime/WhatsApp): the screen blanks near the
  /// ear, and lights back up the instant the user switches to speaker (the
  /// phone isn't held to their face anymore) or the call ends, re-acquiring
  /// if they switch back to earpiece while still connected. Video calls
  /// never acquire it — the user is looking at the screen, not holding it
  /// up (same `widget.video` distinction [_speakerOn]'s default already
  /// uses). Safe/cheap to call on every lifecycle/speaker change:
  /// [CallUseCase.setProximityWakeLockActive] no-ops when the requested
  /// state already matches what's applied.
  void _syncProximityWakeLock() {
    final shouldBeActive =
        !widget.video &&
        !_speakerOn &&
        widget.callUseCase.lifecycle.value == CallLifecycle.active;
    unawaited(widget.callUseCase.setProximityWakeLockActive(shouldBeActive));
  }

  /// The other party hung up, or the connection failed — pop this screen.
  void _handleCallEnded() {
    _timer?.cancel();
    if (mounted && Navigator.of(context).canPop()) Navigator.pop(context);
  }

  @override
  void dispose() {
    _timer?.cancel();
    // REQ-PLAT-028: defensive — this screen going away must never leave the
    // real screen blanked (CallUseCase._teardown already releases it on a
    // real call end too; this covers this screen being removed from the
    // tree for any other reason while it was the last thing holding it).
    unawaited(widget.callUseCase.setProximityWakeLockActive(false));
    final cu = widget.callUseCase;
    cu.remoteStream.removeListener(_onRemoteStreamChanged);
    cu.localStream.removeListener(_onLocalStreamChanged);
    cu.lifecycle.removeListener(_onLifecycleChanged);
    if (identical(cu.onCallEnded, _handleCallEnded)) cu.onCallEnded = null;
    _localRenderer.dispose();
    _remoteRenderer.dispose();
    super.dispose();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsed += const Duration(seconds: 1));
    });
  }

  String get _formatted =>
      '${_elapsed.inMinutes.toString().padLeft(2, '0')}:${(_elapsed.inSeconds % 60).toString().padLeft(2, '0')}';

  String _statusText(L10n l10n) {
    switch (widget.callUseCase.lifecycle.value) {
      case CallLifecycle.ringing:
        return widget.incoming
            ? l10n.callScreenIncomingCall
            : l10n.callScreenRinging;
      case CallLifecycle.connecting:
        return l10n.callScreenConnecting;
      case CallLifecycle.active:
        return l10n.callScreenConnected;
      case CallLifecycle.ended:
        return l10n.callScreenCallEnded;
      case CallLifecycle.idle:
        return widget.incoming
            ? l10n.callScreenIncomingCall
            : l10n.callScreenConnecting;
    }
  }

  String get _roomLabel {
    final backend = BareChatBackend.screen();
    if (backend.isInitialized) {
      for (final room in backend.rooms) {
        if (room.id == widget.roomId) {
          final name = room.displayName;
          if (name.isNotEmpty) return name;
          break;
        }
      }
    }
    final id = widget.roomId;
    return id.length > 30 ? '${id.substring(0, 30)}…' : id;
  }

  Future<void> _onEndPressed() async {
    _timer?.cancel();
    if (widget.incoming && !_answered) {
      await widget.callUseCase.declineCall(widget.roomId, widget.callId);
    } else {
      await widget.callUseCase.hangUp();
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final hasRemoteVideo =
        widget.video &&
        _renderersReady &&
        widget.callUseCase.remoteStream.value != null;
    final hasLocalPreview =
        widget.video &&
        _renderersReady &&
        _cameraOn &&
        widget.callUseCase.localStream.value != null;
    return Scaffold(
      // Fixed on purpose: call screen is a black full-screen surface with white text in every theme.
      backgroundColor: const Color(0xFF000000),
      body: SafeArea(
        child: Stack(
          children: [
            if (hasRemoteVideo)
              Positioned.fill(
                child: RTCVideoView(
                  _remoteRenderer,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                ),
              ),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Spacer(flex: 2),
                if (!hasRemoteVideo) ...[
                  CircleAvatar(
                    radius: 48,
                    backgroundColor: theme.colorScheme.primaryContainer,
                    child: BCIcon(
                      BCIcons.user,
                      size: 48,
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                Text(
                  l10n.callScreenRoomLabel(_roomLabel),
                  style: const TextStyle(
                    color: Color(0xFFFFFFFF),
                    fontSize: 18,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  widget.video ? l10n.videoCall : l10n.voiceCall,
                  style: const TextStyle(
                    color: Color(0xB3FFFFFF),
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _statusText(l10n),
                  style: const TextStyle(
                    color: Color(0x62FFFFFF),
                    fontSize: 14,
                  ),
                ),
                const Spacer(flex: 2),
                if (_timer != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 24),
                    child: Text(
                      l10n.callScreenCallDuration(_formatted),
                      style: const TextStyle(
                        color: Color(0xB3FFFFFF),
                        fontSize: 24,
                      ),
                    ),
                  ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    Tooltip(
                      message: l10n.callScreenMuteMicrophone,
                      child: IconButton(
                        icon: BCIcon(
                          _muted ? BCIcons.micOff : BCIcons.mic,
                          color: Color(0xFFFFFFFF),
                        ),
                        onPressed: () => setState(() {
                          _muted = !_muted;
                          widget.callUseCase.setMuted(_muted);
                        }),
                      ),
                    ),
                    Tooltip(
                      message: l10n.callScreenToggleCamera,
                      child: IconButton(
                        icon: BCIcon(
                          _cameraOn ? BCIcons.video : BCIcons.videoOff,
                          color: Color(0xFFFFFFFF),
                        ),
                        onPressed: () => setState(() {
                          _cameraOn = !_cameraOn;
                          widget.callUseCase.setCameraEnabled(_cameraOn);
                        }),
                      ),
                    ),
                    Tooltip(
                      message: l10n.callScreenSpeakerMode,
                      child: IconButton(
                        icon: BCIcon(
                          _speakerOn ? BCIcons.volume : BCIcons.volumeOff,
                          color: Color(0xFFFFFFFF),
                        ),
                        onPressed: () {
                          setState(() => _speakerOn = !_speakerOn);
                          unawaited(
                            widget.callUseCase.setSpeakerphoneOn(_speakerOn),
                          );
                          // REQ-PLAT-028: switching to speaker means the
                          // phone is no longer held to the ear — release
                          // the proximity wake lock; switching back to
                          // earpiece re-acquires it if the call is active.
                          _syncProximityWakeLock();
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    if (widget.incoming && !_answered)
                      // REQ-PLAT-025: this FAB had no Tooltip at all, while
                      // its sibling "End call" FAB a few lines below (same
                      // Row) does — a VoiceOver user landing on an incoming
                      // call had a labeled way to reject it but no way to
                      // learn what the green button next to it does.
                      Tooltip(
                        message: l10n.callScreenAcceptCall,
                        child: FloatingActionButton.large(
                          heroTag: 'accept',
                          backgroundColor: BCPalette.of(context).acc,
                          onPressed: () async {
                            setState(() => _answered = true);
                            try {
                              await widget.callUseCase.answerCall(
                                widget.roomId,
                                widget.callId,
                                video: widget.video,
                              );
                            } catch (e) {
                              if (!context.mounted) return;
                              Navigator.of(context).pop();
                            }
                          },
                          child: BCIcon(
                            BCIcons.handset,
                            color: BCPalette.of(context).accInk,
                          ),
                        ),
                      ),
                    Tooltip(
                      message: l10n.callScreenEndCall,
                      child: FloatingActionButton.large(
                        heroTag: 'end',
                        backgroundColor: BCPalette.of(context).red,
                        onPressed: _onEndPressed,
                        child: Icon(
                          Icons.phone_disabled_outlined,
                          color: Theme.of(context).colorScheme.onError,
                        ),
                      ),
                    ),
                  ],
                ),
                const Spacer(),
              ],
            ),
            if (hasLocalPreview)
              Positioned(
                right: 16,
                top: 16,
                width: 100,
                height: 140,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: RTCVideoView(
                    _localRenderer,
                    mirror: true,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
