// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Round inline player for a video note (REQ-MEDIA-071).
import 'dart:io';

import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/video_thumbnailer.dart'
    show formatVideoDuration;
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show ChatIds, ChatKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Diameter of the circle in logical pixels.
const double videoNoteDiameter = 200;

/// A video note as a circle (ClipOval + cover crop) with a thin ring. The
/// poster frame and a play icon show before the first tap; a tap loads the
/// video (decrypting it first when [videoFile] is set), plays it with sound
/// and draws progress on the ring; a second tap pauses.
class VideoNoteBubble extends StatefulWidget {
  /// Plain video URL, or null when the video is encrypted ([videoFile]).
  final String? videoUrl;
  final Map<String, dynamic>? videoFile;
  final String? jobId;
  final String? thumbnailUrl;
  final Map<String, dynamic>? thumbnailFile;
  final int? durationSeconds;

  /// Test seam: builds the controller instead of resolving [videoUrl]/
  /// [videoFile].
  final Future<VideoPlayerController?> Function()? controllerOverride;

  const VideoNoteBubble({
    super.key,
    this.videoUrl,
    this.videoFile,
    this.jobId,
    this.thumbnailUrl,
    this.thumbnailFile,
    this.durationSeconds,
    this.controllerOverride,
  });

  @override
  State<VideoNoteBubble> createState() => _VideoNoteBubbleState();
}

class _VideoNoteBubbleState extends State<VideoNoteBubble> {
  VideoPlayerController? _controller;
  bool _loading = false;
  bool _errored = false;

  @override
  void dispose() {
    _controller?.removeListener(_onTick);
    _controller?.dispose();
    super.dispose();
  }

  void _onTick() {
    final c = _controller;
    if (!mounted || c == null) return;
    final v = c.value;
    // At the end: rewind and show the poster/play state again.
    if (v.isInitialized &&
        !v.isPlaying &&
        v.duration > Duration.zero &&
        v.position >= v.duration) {
      c.seekTo(Duration.zero);
    }
    setState(() {});
  }

  Future<VideoPlayerController?> _create() async {
    final override = widget.controllerOverride;
    if (override != null) return override();
    final file = widget.videoFile;
    if (file != null) {
      final path = await EncryptedMediaCache.resolve(
        widget.jobId ?? file['url']?.toString() ?? '',
        file,
      );
      return path == null ? null : VideoPlayerController.file(File(path));
    }
    final url = widget.videoUrl;
    return url == null || url.isEmpty
        ? null
        : VideoPlayerController.networkUrl(Uri.parse(url));
  }

  Future<void> _onTap() async {
    final c = _controller;
    if (c != null && c.value.isInitialized) {
      if (c.value.isPlaying) {
        await c.pause();
      } else {
        await c.play();
      }
      return;
    }
    if (_loading) return;
    setState(() {
      _loading = true;
      _errored = false;
    });
    try {
      final created = await _create();
      if (created == null) throw StateError('no video source');
      if (!mounted) {
        await created.dispose();
        return;
      }
      await created.initialize();
      if (!mounted) {
        await created.dispose();
        return;
      }
      _controller = created..addListener(_onTick);
      await created.play();
    } catch (_) {
      if (mounted) _errored = true;
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = _controller;
    final v = c?.value;
    final ready = c != null && v!.isInitialized;
    final playing = ready && v.isPlaying;
    final total = ready ? v.duration.inMilliseconds : 0;
    final progress = total > 0
        ? (v!.position.inMilliseconds / total).clamp(0.0, 1.0)
        : 0.0;
    final seconds =
        widget.durationSeconds ?? (ready ? v.duration.inSeconds : null);
    final showPoster = !ready || (!playing && v.position == Duration.zero);

    final circle = SizedBox(
      width: videoNoteDiameter,
      height: videoNoteDiameter,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.all(3),
            child: ClipOval(
              child: ColoredBox(
                color: theme.colorScheme.surfaceContainerHigh,
                child: ready
                    ? FittedBox(
                        fit: BoxFit.cover,
                        clipBehavior: Clip.hardEdge,
                        child: SizedBox(
                          width: v.size.width,
                          height: v.size.height,
                          child: VideoPlayer(c),
                        ),
                      )
                    : (widget.thumbnailUrl != null ||
                          widget.thumbnailFile != null)
                    ? BCMediaImage(
                        url: widget.thumbnailUrl,
                        file: widget.thumbnailFile,
                        jobId: widget.jobId == null
                            ? null
                            : '${widget.jobId}:thumb',
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      )
                    : null,
              ),
            ),
          ),
          // Thin ring; fills with playback progress.
          IgnorePointer(
            child: CircularProgressIndicator(
              value: playing || (ready && progress > 0) ? progress : 1,
              strokeWidth: 3,
              color: theme.colorScheme.primary,
              backgroundColor: playing || progress > 0
                  ? theme.colorScheme.primary.withValues(alpha: 0.2)
                  : theme.colorScheme.primary.withValues(alpha: 0.5),
            ),
          ),
          if (showPoster)
            Center(
              child: _loading
                  ? const SizedBox(
                      width: 32,
                      height: 32,
                      child: CircularProgressIndicator(strokeWidth: 3),
                    )
                  : BCIcon(
                      _errored ? BCIcons.alert : BCIcons.playCircle,
                      size: 48,
                      // Fixed on purpose: white play glyph over a video thumbnail.
                      color: const Color(0xFFFFFFFF),
                    ),
            ),
        ],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        withSemanticsId(
          ChatIds.videoNoteBubble,
          Semantics(
            button: true,
            label: playing
                ? (maybeL10n(context)?.videoNotePause ?? 'Pause video message')
                : (maybeL10n(context)?.videoNotePlay ?? 'Play video message'),
            child: GestureDetector(
              key: ChatKeys.videoNoteBubble,
              behavior: HitTestBehavior.opaque,
              onTap: _onTap,
              child: circle,
            ),
          ),
        ),
        if (seconds != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              formatVideoDuration(seconds),
              style: theme.textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}
