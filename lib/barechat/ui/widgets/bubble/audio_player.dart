// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_AUDIO_PLAYER
/// purpose: Inline player of an audio or voice message.
// END_BUBBLE_AUDIO_PLAYER
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:barechat/barechat/features/dev_media_seek.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:url_launcher/url_launcher.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// purpose: Location bubble (FC #2018): shows coordinates and a map link.
/// In-app voice message player (FC #3125): play/pause + progress bar.
class AudioMessagePlayer extends StatefulWidget {
  /// Exactly one of [url]/[file] is expected — see BCMessageBubble.imageFile's
  /// doc comment for the same plain-vs-encrypted split (a voice message is
  /// just m.audio, subject to the exact same encrypted-attachment fix as
  /// image/video/file).
  final String? url;
  final Map<String, dynamic>? file;
  final String? jobId;
  final String duration;
  final int? durationSeconds;
  final String meta;
  final bool outgoing;
  final String sizeText;
  const AudioMessagePlayer({super.key, 
    this.url,
    this.file,
    this.jobId,
    required this.duration,
    this.durationSeconds,
    this.meta = '',
    required this.outgoing,
    this.sizeText = '',
  });

  @override
  State<AudioMessagePlayer> createState() => _AudioMessagePlayerState();
}

class _AudioMessagePlayerState extends State<AudioMessagePlayer> {
  static const _rates = <double>[1.0, 1.5, 2.0];
  static const double _barWidth = 80;

  // Created lazily by _ensurePlayer on the first user action that needs it:
  // a native player (on Linux the first one runs gst_init on the UI thread,
  // seconds with a cold registry) must not exist for a bubble that was only
  // built, scrolled or disposed.
  AudioPlayer? _player;
  bool _playing = false;
  bool _ready = false;
  bool _muted = false;
  bool _loop = false;
  double _volume = 1.0;
  bool _loadError = false;
  int _retryCount = 0;
  double _rate = 1.0;
  Duration _position = Duration.zero;
  Duration? _total;
  // Token identifying this bubble's ownership of DevMediaSeek's audio slots;
  // see initState/dispose. Null until initState runs.
  Object? _seekOwner;

  static const Duration _seekTimeout = Duration(seconds: 5);
  Future<void>? _seekInFlight;

  @override
  void initState() {
    super.initState();
    _seekOwner = Object();
    _publishSeekRegistry();
  }

  void _publishSeekRegistry() {
    DevMediaSeek.audioOwner = _seekOwner;
    DevMediaSeek.audioSeek = _safeSeek;
    DevMediaSeek.audioPosition = () => _position;
    DevMediaSeek.audioDuration = () => _total;
  }

  /// The player, created on first use with the current volume/mute, rate
  /// and loop state applied (setters called earlier only changed the fields).
  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    final player = AudioPlayer();
    _player = player;
    _attachPlayer(player);
    final volume = _muted ? 0.0 : _volume;
    if (volume != 1.0) unawaited(player.setVolume(volume).catchError((_) {}));
    if (_rate != 1.0) {
      unawaited(player.setPlaybackRate(_rate).catchError((_) {}));
    }
    if (_loop) {
      unawaited(player.setReleaseMode(ReleaseMode.loop).catchError((_) {}));
    }
    return player;
  }

  void _attachPlayer(AudioPlayer player) {
    _publishSeekRegistry();
    player.eventStream.listen(
      (_) {},
      onError: (Object _, [StackTrace? _]) {
        if (!mounted) return;
        setState(() {
          _loadError = true;
          _playing = false;
          _ready = false;
        });
      },
    );
    player.onDurationChanged.listen((d) {
      if (!mounted) return;
      setState(() {
        _total = d;
        _ready = true;
      });
    });
    player.onPlayerStateChanged.listen((state) {
      if (!mounted || state == PlayerState.stopped) return;
      setState(() => _ready = true);
    });
    player.onPositionChanged.listen((p) {
      if (!mounted) return;
      setState(() => _position = p);
    });
    player.onPlayerComplete.listen((_) async {
      if (_loop) {
        try {
          await _safeSeek(Duration.zero);
        } catch (_) {}
        return;
      }
      try {
        await _safeSeek(Duration.zero);
      } catch (_) {}
      if (mounted) {
        setState(() {
          _playing = false;
          _position = Duration.zero;
        });
      }
    });
  }

  Future<void> _safeSeek(Duration position) async {
    final seekFuture = _ensurePlayer().seek(position);
    final wrapped = seekFuture.timeout(_seekTimeout);
    _seekInFlight = wrapped;
    try {
      await wrapped;
    } on TimeoutException {
      // Prevent the underlying (possibly 30s) seek future from surfacing as an
      // unhandled exception after we have already timed out and recovered.
      unawaited(seekFuture.catchError((_) {}));
      await _recoverAfterSeekTimeout(position);
      throw AudioSeekTimeoutException(
        'Audio seek timed out after ${_seekTimeout.inSeconds}s',
        position: position,
      );
    } finally {
      if (identical(_seekInFlight, wrapped)) _seekInFlight = null;
    }
  }

  Future<void> _recoverAfterSeekTimeout(Duration position) async {
    final wasPlaying = _playing;
    final restore = position;
    _seekInFlight = null;
    final old = _player;
    try {
      await old?.release();
    } catch (_) {}
    try {
      await old?.dispose();
    } catch (_) {}
    final fresh = AudioPlayer();
    _player = fresh;
    _attachPlayer(fresh);
    await _applyPlayerConfig();
    if (mounted) {
      setState(() {
        _loadError = false;
        _playing = false;
        _position = restore;
      });
    }
    if (wasPlaying) {
      final source = await _source();
      if (source != null) {
        try {
          await fresh.play(source);
        } catch (_) {
          if (mounted) setState(() => _loadError = true);
          return;
        }
        try {
          await fresh.seek(restore).timeout(_seekTimeout);
        } catch (_) {}
        if (mounted) setState(() => _playing = true);
      }
    }
  }

  Future<void> _applyPlayerConfig() async {
    final player = _player;
    if (player == null) return;
    try {
      await player.setVolume(_muted ? 0.0 : _volume);
      await player.setPlaybackRate(_rate);
      await player.setReleaseMode(_loop ? ReleaseMode.loop : ReleaseMode.stop);
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant AudioMessagePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.file != widget.file) {
      _rate = 1.0;
      _player?.setPlaybackRate(1.0);
    }
  }

  @override
  void dispose() {
    // Clear the registry slot only if this bubble still owns it (see the
    // audioOwner comment in initState): a chat view can have several voice
    // bars, and the newest registration is the seek target.
    if (identical(DevMediaSeek.audioOwner, _seekOwner)) {
      DevMediaSeek.audioSeek = null;
      DevMediaSeek.audioPosition = null;
      DevMediaSeek.audioDuration = null;
      DevMediaSeek.audioOwner = null;
    }
    _player?.dispose();
    super.dispose();
  }

  /// Plain (network) source for an unencrypted voice message, or a decrypted
  /// local-file source for an encrypted one (matching the recording's own
  /// encrypted-upload treatment — see ChatController.sendVoiceMessage). Returns
  /// null if the encrypted attachment couldn't be decrypted.
  Future<Source?> _source() async {
    final file = widget.file;
    if (file == null) return UrlSource(widget.url ?? '');
    final path = await EncryptedMediaCache.resolve(
      widget.jobId ?? file['url']?.toString() ?? '',
      file,
    );
    return path != null ? DeviceFileSource(path) : null;
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _ensurePlayer().pause();
      if (mounted) setState(() => _playing = false);
    } else {
      final source = await _source();
      if (source == null) {
        if (mounted) setState(() => _loadError = true);
        return;
      }
      await _ensurePlayer().play(source);
      if (mounted) setState(() => _playing = true);
    }
  }

  Future<void> _retry() async {
    setState(() {
      _loadError = false;
      _playing = true;
      _retryCount++;
    });
    final source = await _source();
    if (source == null) {
      if (mounted)
        setState(() {
          _loadError = true;
          _playing = false;
        });
      return;
    }
    await _ensurePlayer().play(source);
  }

  Future<void> _toggleMute() async {
    final muted = !_muted;
    setState(() {
      _muted = muted;
      if (!muted && _volume <= 0) _volume = 1.0;
    });
    await _player?.setVolume(muted ? 0.0 : _volume);
  }

  /// Toggle loop mode: `ReleaseMode.loop` makes the platform restart the
  /// track after it finishes; switching back to `ReleaseMode.stop` returns
  /// to the normal stop-at-the-end behavior.
  Future<void> _toggleLoop() async {
    final loop = !_loop;
    setState(() => _loop = loop);
    await _player?.setReleaseMode(
      loop ? ReleaseMode.loop : ReleaseMode.stop,
    );
  }

  Future<void> _setVolume(double v) async {
    final value = v.clamp(0.0, 1.0);
    setState(() {
      _volume = value;
      _muted = value <= 0.0;
    });
    await _player?.setVolume(value);
  }

  /// Seek to the tapped position on the progress bar: the local tap offset
  /// over the bar width gives the fraction of the total duration.
  Future<void> _seekTo(Offset localPosition) async {
    final total = _total;
    if (total == null || total.inMilliseconds <= 0) return;
    final ratio = (localPosition.dx / _barWidth).clamp(0.0, 1.0);
    try {
      await _safeSeek(
        Duration(milliseconds: (total.inMilliseconds * ratio).round()),
      );
    } on AudioSeekTimeoutException {
      if (mounted) setState(() => _playing = false);
    } catch (_) {}
  }

  Future<void> _cycleRate() async {
    final idx = _rates.indexOf(_rate);
    final next = _rates[(idx + 1) % _rates.length];
    setState(() => _rate = next);
    await _player?.setPlaybackRate(next);
  }

  /// Seek 10 seconds back from the current position, clamped at the start
  /// of the track so the seek never goes negative.
  Future<void> _skipBack10() async {
    try {
      final currentMs = _position.inMilliseconds - 10000;
      await _safeSeek(Duration(milliseconds: currentMs < 0 ? 0 : currentMs));
    } on AudioSeekTimeoutException {
      if (mounted) setState(() => _playing = false);
    } catch (_) {}
  }

  /// Seek 10 seconds forward from the current position, clamped at the total
  /// duration when it is known so the seek never overshoots the track end.
  Future<void> _skipForward10() async {
    try {
      final total = _total;
      final targetMs = _position.inMilliseconds + 10000;
      final maxMs = total != null ? total.inMilliseconds : targetMs;
      await _safeSeek(
        Duration(milliseconds: targetMs < maxMs ? targetMs : maxMs),
      );
    } on AudioSeekTimeoutException {
      if (mounted) setState(() => _playing = false);
    } catch (_) {}
  }

  /// Remaining playback time as '−N s' while playing, clamped at zero.
  String _remainingLabel() {
    final total = _total;
    if (total == null || total.inMilliseconds <= 0) return '';
    final remainingMs = total.inMilliseconds - _position.inMilliseconds;
    final secs = remainingMs < 0 ? 0 : (remainingMs / 1000).round();
    return '−$secs s';
  }

  /// A duration as 'M:SS' (e.g. '0:12'), used for the progress-bar tooltip.
  static String _fmtMmSs(Duration d) {
    final totalSecs = d.inSeconds;
    final m = totalSecs ~/ 60;
    final s = totalSecs % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final color = widget.outgoing
        ? Theme.of(context).colorScheme.onPrimary
        : Theme.of(context).colorScheme.primary;
    if (_loadError) {
      final muted = color.withValues(alpha: 0.6);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              BCIcon(BCIcons.alert, size: 16, color: muted),
              const SizedBox(width: 6),
              Text(
                l10n?.chatViewAudioLoadFailedLabel ?? 'Could not load audio',
                style: TextStyle(fontSize: BCTokens.sizeBodySmall, color: muted),
              ),
              if (_retryCount > 0) ...[
                const SizedBox(width: 4),
                Text(
                  l10n?.messageBubbleRetryAttempt(_retryCount) ??
                      'Attempt $_retryCount',
                  style: TextStyle(
                    fontSize: BCTokens.sizeMeta,
                    color: muted.withValues(alpha: 0.8),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Tooltip(
                message: l10n?.retry ?? 'Retry',
                child: IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: BCIcon(BCIcons.refresh, size: 18, color: muted),
                  onPressed: _retry,
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: BCTokens.space2),
            child: Text(
              l10n?.chatViewCheckConnectionLabel ?? 'Check your connection',
              style: TextStyle(
                fontSize: BCTokens.sizeMeta,
                fontStyle: FontStyle.italic,
                color: muted.withValues(alpha: 0.8),
              ),
            ),
          ),
        ],
      );
    }
    return withTooltipBoundary(Tooltip(
      message: widget.durationSeconds != null
          ? (maybeL10n(context)?.messageVoiceDurationTooltip(widget.durationSeconds!) ?? 'Voice message (${widget.durationSeconds}s)')
          : (maybeL10n(context)?.voiceMessage ?? 'Voice message'),
      // A Wrap, not a Row: the controls are many fixed-size buttons, so at a
      // narrow bubble width they wrap onto a second line instead of overflowing.
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          withTooltipBoundary(Tooltip(
            message: widget.durationSeconds != null
                ? (maybeL10n(context)?.messageVoicePlayPauseDurationTooltip(widget.durationSeconds!) ?? 'Play/pause voice message (${widget.durationSeconds} s)')
                : (maybeL10n(context)?.messageVoicePlayPauseTooltip ?? 'Play/pause voice message'),
            child: IconButton(
              visualDensity: VisualDensity.compact,
              // No player yet means nothing is loading (it is created on the
              // first play): show play, not a spinner that would animate for as
              // long as the bubble is on screen.
              icon: _ready || _player == null
                  ? BCIcon(
                      _playing ? BCIcons.pause : BCIcons.play,
                      color: color,
                    )
                  : SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: color,
                      ),
                    ),
              onPressed: _toggle,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: l10n?.chatViewSkipBackTooltip ?? 'Skip back 10 seconds',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.replay_10_outlined,
                size: 18,
                color: color.withValues(alpha: 0.8),
              ),
              onPressed: _skipBack10,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message:
                l10n?.chatViewSkipForwardTooltip ?? 'Skip forward 10 seconds',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.forward_10_outlined,
                size: 18,
                color: color.withValues(alpha: 0.8),
              ),
              onPressed: _skipForward10,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: _muted
                ? (maybeL10n(context)?.messageAudioUnmute ?? 'Unmute')
                : (maybeL10n(context)?.messageAudioMute ?? 'Mute'),
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: BCIcon(
                _muted ? BCIcons.volumeOff : BCIcons.volume,
                size: 18,
                color: color.withValues(alpha: _muted ? 0.6 : 1.0),
              ),
              onPressed: _toggleMute,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: (maybeL10n(context)?.audioVolumeTooltip((_volume * 100).round()) ?? 'Volume: ${(_volume * 100).round()}%'),
            child: SizedBox(
              width: 60,
              height: 28,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 2,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 6,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 10,
                  ),
                ),
                // Own node: this Slider's value-indicator OverlayPortal and the
                // enclosing Tooltip's each flag their semantics node as a
                // traversal parent; merged into one node only the first flag
                // survives and the Slider's overlay node is sent with no
                // parent listing it (UIA tree collapse on Windows).
                child: withTooltipBoundary(BCSlider(
                  value: _volume,
                  onChanged: _setVolume,
                  activeColor: color,
                  inactiveColor: color.withValues(alpha: 0.2),
                )),
              ),
            ),
          )),
          withTooltipBoundary(Tooltip(
            message:
                Localizations.of<L10n>(context, L10n)?.messageBubbleSpeedTooltip(_rate.toStringAsFixed(_rate == 1.0 ? 0 : 1)) ??
                'Speed: ${_rate.toStringAsFixed(_rate == 1.0 ? 0 : 1)}× — tap to cycle',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  BCIcon(
                    BCIcons.gauge,
                    size: 16,
                    color: color.withValues(alpha: _rate == 1.0 ? 0.6 : 1.0),
                  ),
                  Text(
                    '${_rate.toStringAsFixed(_rate == 1.0 ? 0 : 1)}×',
                    style: TextStyle(
                      fontSize: BCTokens.sizeChip,
                      height: 1,
                      color: color.withValues(alpha: _rate == 1.0 ? 0.6 : 1.0),
                    ),
                  ),
                ],
              ),
              onPressed: _cycleRate,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: l10n?.chatViewLoopTooltip ?? 'Loop',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.repeat_outlined,
                size: 18,
                color: color.withValues(alpha: _loop ? 1.0 : 0.6),
              ),
              onPressed: _toggleLoop,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: widget.sizeText.isEmpty
                ? (maybeL10n(context)?.messageDownloadAudioTooltip ?? 'Download audio')
                : (maybeL10n(context)?.messageDownloadAudioSizeTooltip(widget.sizeText) ?? 'Download audio (${widget.sizeText})'),
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: BCIcon(
                BCIcons.download,
                size: 18,
                color: color.withValues(alpha: 0.8),
              ),
              onPressed: () async {
                // Encrypted attachment: there is no plaintext URL to open
                // externally — decrypt to a local temp file first (same
                // EncryptedMediaCache path playback itself uses) and open that.
                final file = widget.file;
                final uri = file != null
                    ? await EncryptedMediaCache.resolve(
                        widget.jobId ?? file['url']?.toString() ?? '',
                        file,
                      ).then((path) => path != null ? Uri.file(path) : null)
                    : Uri.parse(widget.url ?? '');
                if (uri != null && await canLaunchUrl(uri))
                  await launchUrl(uri);
              },
            ),
          )),
          if (_total != null && _total!.inSeconds > 0) ...[
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // REQ-THEME-019: NOT converted this pass. This is an audio
                // scrubber — `onTapDown`'s `d.localPosition` is a continuous
                // position along the bar, not a single discrete action, so
                // the established Semantics(button)+Material+InkWell pattern
                // used everywhere else in this file doesn't fit: InkWell's
                // `onTap` carries no position information to seek to, and
                // Enter/Space has no natural "where" to seek. Making this
                // genuinely keyboard-accessible would mean a real slider
                // widget/semantics (increase/decrease actions, a value
                // label) — a bigger, separate redesign, not a mechanical
                // GestureDetector->InkWell swap. See REQ-THEME-019.
                Tooltip(
                  message: '${_fmtMmSs(_position)} / ${_fmtMmSs(_total!)}',
                  child: GestureDetector(
                    onTapDown: (d) => _seekTo(d.localPosition),
                    child: SizedBox(
                      width: _barWidth,
                      child: LinearProgressIndicator(
                        value:
                            _position.inMilliseconds / _total!.inMilliseconds,
                        color: color,
                        backgroundColor: color.withValues(alpha: 0.2),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_fmtMmSs(_position)} / ${_fmtMmSs(_total!)}',
                  style: TextStyle(
                    fontSize: BCTokens.sizeChip,
                    color: color.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
            if (_playing) ...[
              const SizedBox(width: 6),
              Tooltip(
                message:
                    l10n?.chatViewEqualizerAnimationTooltip ??
                    'Equalizer animation',
                child: _AudioEqualizer(color: color),
              ),
            ],
            const SizedBox(width: 6),
            Tooltip(
              message: l10n?.chatViewTimeLeftTooltip ?? 'Time left',
              child: Text(
                _remainingLabel(),
                style: TextStyle(
                  fontSize: BCTokens.sizeMeta,
                  color: color.withValues(alpha: 0.7),
                ),
              ),
            ),
          ] else
            Text(widget.duration, style: TextStyle(fontSize: BCTokens.sizeBodySmall, color: color)),
          if (widget.meta.isNotEmpty) ...[
            const SizedBox(width: 8),
            Text(
              widget.meta,
              style: TextStyle(
                fontSize: BCTokens.sizeMeta,
                color: color.withValues(alpha: 0.7),
              ),
            ),
          ],
        ],
      ),
    ));
  }
}

/// Small animated equalizer row shown while an audio message is playing,
/// alongside (not replacing) the progress bar.
class _AudioEqualizer extends StatefulWidget {
  final Color color;
  const _AudioEqualizer({required this.color});

  @override
  State<_AudioEqualizer> createState() => _AudioEqualizerState();
}

class _AudioEqualizerState extends State<_AudioEqualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool? _reduceMotion;

  /// Phase offsets per bar so the bars move independently (equalizer feel).
  static const _phases = <double>[0.0, 0.35, 0.6, 0.2];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // REQ-PLAT-038: this indefinitely-repeating pulse is purely decorative
    // (the audio itself plays regardless) — exactly the kind of continuous
    // motion the system "reduce motion" preference is meant to suppress.
    // didChangeDependencies (rather than initState) both runs before the
    // first build and re-fires if the user toggles the setting while this
    // is on screen, via the MediaQuery dependency reduceMotionOf creates.
    final reduceMotion = reduceMotionOf(context);
    if (reduceMotion != _reduceMotion) {
      _reduceMotion = reduceMotion;
      if (reduceMotion) {
        _controller
          ..stop()
          ..value =
              0.5; // static, mid-height bars instead of a frozen mid-pulse frame
      } else {
        _controller.repeat(reverse: true);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Triangular wave in [0,1] per bar: smoothly rises and falls.
  double _barHeight(double t, int i) {
    final shifted = (t + _phases[i % _phases.length]) % 1.0;
    return shifted < 0.5 ? shifted * 2 : (1 - shifted) * 2;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < _phases.length; i++)
              // REQ-L10N-002: deliberately left physical — a uniform gap
              // between visually-identical decorative bars carries no
              // reading-order meaning, so mirroring it under RTL (moving
              // the trailing gap after the last bar to a leading gap
              // before the first) would be visually indistinguishable
              // from leaving it alone.
              Padding(
                padding: const EdgeInsets.only(right: BCTokens.space2),
                child: Container(
                  width: 3,
                  height: 4 + 8 * _barHeight(t, i),
                  decoration: BoxDecoration(
                    color: widget.color.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Structured error surfaced when an audio seek does not complete within the
/// bounded timeout. Keeps the failure explicit instead of leaving
/// an unhandled 30s platform timeout hanging on the Dart side.
class AudioSeekTimeoutException implements Exception {
  final String message;
  final Duration position;
  const AudioSeekTimeoutException(this.message, {required this.position});
  @override
  String toString() => message;
}
