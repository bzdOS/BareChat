// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Fullscreen in-app video player (REQ-MEDIA-009/010/011/018/019).
/// Mirrors [BCImagePreview]'s structure (black Scaffold, no PopScope so the
/// system back gesture/hardware back just pops the route — FC #667) but for
/// `m.video` messages: play/pause, a seek bar, and a playback-speed
/// bottomsheet anchored on this screen rather than the chat list (FC #690).
/// Controls are hidden until the video area is tapped and hide again on a
/// second tap (FC #1824). The video is always laid out via [AspectRatio] so
/// it is never stretched, cropped, or squeezed into a square (FC #1962).
import 'dart:io';

import 'package:barechat/barechat/features/dev_media_seek.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:barechat/barechat/ui/utils.dart' show BCSlider;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class BCVideoPreview extends StatefulWidget {
  /// Exactly one of [videoUrl]/[videoFile] is expected — see
  /// BCMessageBubble.imageFile's doc comment for the same plain-vs-encrypted
  /// split. [jobId] is required alongside [videoFile].
  final String? videoUrl;
  final Map<String, dynamic>? videoFile;
  final String? jobId;
  final double? aspectRatio;
  const BCVideoPreview({
    super.key,
    this.videoUrl,
    this.videoFile,
    this.jobId,
    this.aspectRatio,
  });

  @override
  State<BCVideoPreview> createState() => _BCVideoPreviewState();
}

class _BCVideoPreviewState extends State<BCVideoPreview> {
  static const _speeds = <double>[0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  VideoPlayerController? _controller;
  bool _initializing = true;
  bool _errored = false;
  bool _controlsVisible = false;
  double _speed = 1.0;

  @override
  void initState() {
    super.initState();
    _setUp();
  }

  Future<void> _setUp() async {
    final file = widget.videoFile;
    final Uri? source;
    final bool isLocalFile;
    if (file != null) {
      // Encrypted attachment: decrypt to a local temp file first — there is
      // no plaintext to stream from the network the way an unencrypted
      // video's mxc URL provides one directly.
      final path = await EncryptedMediaCache.resolve(
        widget.jobId ?? file['url']?.toString() ?? '',
        file,
      );
      source = path != null ? Uri.file(path) : null;
      isLocalFile = true;
    } else {
      source = widget.videoUrl != null ? Uri.parse(widget.videoUrl!) : null;
      isLocalFile = false;
    }
    if (!mounted) return;
    if (source == null) {
      setState(() {
        _initializing = false;
        _errored = true;
      });
      return;
    }
    final controller = isLocalFile
        ? VideoPlayerController.file(File(source.toFilePath()))
        : VideoPlayerController.networkUrl(source);
    _controller = controller..addListener(_onTick);
    // Publish to the debug seek registry so `ext.barechat.seek` (and
    // `devctl.py seek`) can move playback without synthesising coordinates
    // on a chrome that auto-hides (FC #1824). Empty in release builds: the
    // extension that reads these slots is never registered without a VM
    // Service connection. See dev_media_seek.dart for the full rationale.
    DevMediaSeek.videoSeek = controller.seekTo;
    DevMediaSeek.videoPosition = () => controller.value.position;
    DevMediaSeek.videoDuration = () => controller.value.duration;
    DevMediaSeek.videoShowControls = () {
      if (mounted) setState(() => _controlsVisible = true);
    };
    controller
        .initialize()
        .then((_) {
          if (!mounted) return;
          setState(() => _initializing = false);
          controller.play();
        })
        .catchError((Object error, StackTrace stackTrace) {
          debugPrint('BCVideoPreview: initialize failed: $error');
          debugPrintStack(stackTrace: stackTrace);
          if (!mounted) return;
          setState(() {
            _initializing = false;
            _errored = true;
          });
        });
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    // The fullscreen player is a pushed route: at most one exists at a time,
    // so unconditionally clearing the registry slots is safe. (A second one
    // that somehow mounted later would already have overwritten them.)
    DevMediaSeek.videoSeek = null;
    DevMediaSeek.videoPosition = null;
    DevMediaSeek.videoDuration = null;
    DevMediaSeek.videoShowControls = null;
    _controller?.removeListener(_onTick);
    _controller?.dispose();
    super.dispose();
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
  }

  Future<void> _togglePlay() async {
    final c = _controller;
    if (c == null) return;
    if (c.value.isPlaying) {
      await c.pause();
    } else {
      await c.play();
    }
  }

  /// Playback-speed picker (FC #690: must open over the video itself, not
  /// wherever the chat list happens to be — anchoring on `context` from
  /// within this screen guarantees that).
  Future<void> _pickSpeed() async {
    final chosen = await showModalBottomSheet<double>(
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final speed in _speeds)
                ListTile(
                  leading: BCIcon(
                    speed == _speed ? BCIcons.checkCircle : BCIcons.gauge,
                    color: speed == _speed
                        ? Theme.of(ctx).colorScheme.primary
                        : null,
                  ),
                  title: Text(_speedLabel(speed)),
                  onTap: () => Navigator.pop(ctx, speed),
                ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() => _speed = chosen);
    await _controller?.setPlaybackSpeed(chosen);
  }

  static String _speedLabel(double speed) =>
      '${speed == speed.roundToDouble() ? speed.toInt() : speed}×';

  static String _fmt(Duration d) {
    if (d.isNegative) return '0:00';
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    final mm = h > 0 ? m.toString().padLeft(2, '0') : m.toString();
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final value = _controller?.value ?? VideoPlayerValue.uninitialized();
    final ratio = value.isInitialized && value.size.height > 0
        ? value.aspectRatio
        : (widget.aspectRatio ?? 16 / 9);
    final showChrome = _controlsVisible || _initializing || _errored;
    final l10n = L10n.of(context);
    return Scaffold(
      // Fixed on purpose: full-screen video, black backdrop, white controls on black scrims in every theme.
      backgroundColor: const Color(0xFF000000),
      // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
      // touch only, invisible to keyboard focus traversal despite being
      // the only way to show/hide the playback chrome. Converted to
      // Material + InkWell (focusable and Enter/Space-activatable by
      // default), but — unlike every other conversion in this sweep —
      // deliberately NOT wrapped in ExcludeSemantics: the Stack below
      // contains real, independently Tab-focusable controls of its own
      // (the back button, play/pause, the seek Slider, the speed picker),
      // and ExcludeSemantics would strip their screen-reader semantics
      // entirely — a worse regression than the minor "this button's label
      // might pick up a stray duplicate line or two" cosmetic issue
      // ExcludeSemantics exists to avoid elsewhere. Those nested controls
      // keep their own independent focus nodes and semantics regardless of
      // this wrapping (Semantics/ExcludeSemantics only affect the
      // accessibility tree consumed by screen readers, never the separate
      // Focus-node tree that physical keyboard Tab traversal walks), so
      // nothing about their own reachability changes. See
      // REQ-THEME-019.
      //
      // REQ-THEME-019 (focus visibility, WCAG 2.1 SC 2.4.7): explicit
      // `focusColor` added below. Without it, `InkWell` falls back to
      // `Theme.of(context).focusColor`, which in this app's *light* theme
      // is `Color(0x1F000000)` (black 12%, theme_data.dart's default) —
      // and this Scaffold's own `backgroundColor` a few lines up is
      // unconditionally `Color(0xFF000000)`, regardless of the app's light/dark
      // theme setting (this fullscreen video player always uses a black
      // backdrop by design). Painting a black-alpha tint over a literally
      // black background is mathematically identical to painting nothing,
      // so a light-theme keyboard-only user saw zero visible change when
      // this became focused. Confirmed empirically (before this fix) by
      // test/barechat/focus_visibility_test.dart capturing zero differing
      // pixels within this InkWell's bounds between an unfocused and a
      // Tab-focused frame in light theme (the same capture in dark theme
      // already showed a real difference, since dark theme's default
      // focusColor is white-tinted). Fixed with `Color(0x3DFFFFFF)` — the
      // same always-visible-on-black tint story_viewer.dart's reply
      // affordance already uses for the identical reason, rather than
      // inventing a new color — which no longer depends on
      // `Theme.of(context)` at all, so it stays visible in both themes.
      body: Semantics(
        button: true,
        label: l10n.showOrHideVideoPlaybackControls,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            focusColor: const Color(0x3DFFFFFF),
            onTap: _errored ? null : _toggleControls,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  child: _errored
                      ? _buildError()
                      : AspectRatio(
                          aspectRatio: ratio,
                          child: _initializing || _controller == null
                              ? _buildLoading()
                              : VideoPlayer(_controller!),
                        ),
                ),
                // Top bar: back button. Hidden until tapped (FC #1824), except
                // while loading/errored so the user is never stuck with no way
                // back.
                AnimatedOpacity(
                  opacity: showChrome ? 1 : 0,
                  // REQ-PLAT-038: purely decorative — `IgnorePointer` below
                  // already gates the back button's actual hit-testing on the
                  // same `showChrome` boolean directly, not on this fade
                  // having finished, so an instant show/hide under
                  // reduce-motion changes only the paint, not the behavior.
                  duration: reduceMotionOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 200),
                  child: IgnorePointer(
                    ignoring: !showChrome,
                    child: Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x8A000000), Color(0x00000000)],
                        ),
                      ),
                      child: SafeArea(
                        bottom: false,
                        child: Row(
                          children: [
                            IconButton(
                              tooltip: l10n.back,
                              icon: const BCIcon(
                                BCIcons.arrowL,
                                color: Color(0xFFFFFFFF),
                              ),
                              onPressed: () => Navigator.of(context).maybePop(),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                // Bottom bar: play/pause, seek bar, speed. Hidden until tapped.
                if (!_errored && !_initializing)
                  AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    // REQ-PLAT-038: same reasoning as the top bar's
                    // AnimatedOpacity above — purely decorative, gated
                    // independently by `IgnorePointer`.
                    duration: reduceMotionOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 200),
                    child: IgnorePointer(
                      ignoring: !_controlsVisible,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [Color(0x8A000000), Color(0x00000000)],
                            ),
                          ),
                          child: SafeArea(
                            top: false,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    const SizedBox(width: 12),
                                    Text(
                                      _fmt(value.position),
                                      style: const TextStyle(
                                        color: Color(0xFFFFFFFF),
                                        fontSize: 12,
                                      ),
                                    ),
                                    Expanded(
                                      child: value.duration.inMilliseconds > 0
                                          ? SliderTheme(
                                              data: SliderTheme.of(context)
                                                  .copyWith(
                                                    trackHeight: 2,
                                                    thumbShape:
                                                        const RoundSliderThumbShape(
                                                          enabledThumbRadius: 6,
                                                        ),
                                                  ),
                                              child: BCSlider(
                                                value: value
                                                    .position
                                                    .inMilliseconds
                                                    .clamp(
                                                      0,
                                                      value
                                                          .duration
                                                          .inMilliseconds,
                                                    )
                                                    .toDouble(),
                                                max: value
                                                    .duration
                                                    .inMilliseconds
                                                    .toDouble(),
                                                activeColor: const Color(0xFFFFFFFF),
                                                inactiveColor: const Color(0x3DFFFFFF),
                                                onChanged: (v) =>
                                                    _controller?.seekTo(
                                                      Duration(
                                                        milliseconds: v.round(),
                                                      ),
                                                    ),
                                              ),
                                            )
                                          : const SizedBox(),
                                    ),
                                    Text(
                                      _fmt(value.duration),
                                      style: const TextStyle(
                                        color: Color(0xFFFFFFFF),
                                        fontSize: 12,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                  ],
                                ),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    IconButton(
                                      tooltip: value.isPlaying
                                          ? l10n.pause
                                          : l10n.play,
                                      icon: BCIcon(
                                        value.isPlaying
                                            ? BCIcons.pause
                                            : BCIcons.play,
                                        color: const Color(0xFFFFFFFF),
                                        size: 32,
                                      ),
                                      onPressed: _togglePlay,
                                    ),
                                    TextButton.icon(
                                      onPressed: _pickSpeed,
                                      icon: const BCIcon(
                                        BCIcons.gauge,
                                        color: Color(0xFFFFFFFF),
                                      ),
                                      label: Text(
                                        _speedLabel(_speed),
                                        style: const TextStyle(
                                          color: Color(0xFFFFFFFF),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                // Center play/pause affordance while controls are hidden and
                // paused, so a paused video doesn't look stuck with no obvious
                // way to resume it.
                if (!_errored &&
                    !_initializing &&
                    !_controlsVisible &&
                    !value.isPlaying)
                  Center(
                    child: IconButton(
                      tooltip: l10n.play,
                      icon: const BCIcon(
                        BCIcons.playCircle,
                        color: Color(0xB3FFFFFF),
                        size: 64,
                      ),
                      onPressed: _togglePlay,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoading() =>
      const Center(child: CircularProgressIndicator(color: Color(0xFFFFFFFF)));

  Widget _buildError() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const BCIcon(BCIcons.alert, size: 48, color: Color(0x8AFFFFFF)),
        const SizedBox(height: 8),
        Text(
          L10n.of(context).failedToLoadVideo,
          style: const TextStyle(color: Color(0x8AFFFFFF)),
        ),
      ],
    ),
  );
}
