// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_VIDEO_CONTENT

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/video_thumbnailer.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/video_platform.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// purpose: Video content in the timeline (REQ-MEDIA-009/011/018/040): shows
/// the extracted poster frame at the video's own aspect ratio when the
/// sender attached one, or a themed placeholder card otherwise — either way
/// sized via [AspectRatio] so nothing is ever stretched, cropped, or
/// squeezed into a square (FC #1962). Tapping opens the in-app fullscreen
/// player where supported ([inAppVideoAvailable]); on
/// platforms without a `video_player` backend (Linux, Windows) [onTap]
/// falls back to the pre-existing external-launch behavior instead.
class VideoContent extends StatefulWidget {
  final String? thumbnailUrl;
  final Map<String, dynamic>? thumbnailFile;
  final String? jobId;
  final double aspectRatio;
  final int? durationSeconds;
  /// Null while the video is still being sent: there is nothing to play.
  final VoidCallback? onTap;

  /// The own send's poster in place of a server one.
  final Widget? pending;
  // The file name (event body, same source as the image bubble's label) so a
  // screen reader can tell which video the play/open button belongs to.
  final String? name;
  // REQ-MEDIA-034: 'autoImages' ("Auto-load images") previously only gated
  // ImageContent — a video's poster-frame thumbnail always fetched
  // regardless of the toggle, so turning it off didn't stop video preview
  // frames from loading the way it stopped images. Mirrors ImageContent's
  // own `autoLoad`/`_load` gate exactly: a "Tap to load" placeholder is
  // shown first, and tapping it only reveals the thumbnail (a second tap —
  // widget.onTap — is what actually opens the fullscreen player), just like
  // an image's first tap loads and a second tap opens the viewer.
  final bool autoLoad;
  final ImageProvider? placeholder;
  final VoidCallback? onShown;
  const VideoContent({
    this.placeholder,
    this.onShown,
    this.pending,
    super.key,
    required this.thumbnailUrl,
    this.thumbnailFile,
    this.jobId,
    required this.aspectRatio,
    required this.durationSeconds,
    required this.onTap,
    this.name,
    this.autoLoad = true,
  });

  @override
  State<VideoContent> createState() => _VideoContentState();
}

class _VideoContentState extends State<VideoContent> {
  bool _thumbnailErrored = false;
  late bool _load = widget.autoLoad;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final ratio = widget.aspectRatio > 0 ? widget.aspectRatio : 16 / 9;
    final durationSeconds = widget.durationSeconds;
    if (!_load) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: () => setState(() => _load = true),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: AspectRatio(
              aspectRatio: ratio,
              child: Container(
                color: theme.colorScheme.surfaceContainerHigh,
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    BCIcon(
                      BCIcons.video,
                      size: 28,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n?.chatViewTapToLoadVideoPreviewLabel ??
                          'Tap to load video preview',
                      style: TextStyle(fontSize: BCTokens.sizeBodySmall),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final videoName = widget.name;
    final playLabel = inAppVideoAvailable
        ? (videoName == null
              ? (l10n?.chatViewPlayVideoLabel ?? 'Play video')
              : (l10n?.chatViewPlayVideoNamedLabel(videoName) ??
                    'Play video $videoName'))
        : (videoName == null
              ? (l10n?.chatViewOpenVideoLabel ?? 'Open video')
              : (l10n?.chatViewOpenVideoNamedLabel(videoName) ??
                    'Open video $videoName'));
    return Tooltip(
      message: widget.onTap == null ? (videoName ?? '') : playLabel,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
        // touch only, invisible to keyboard focus traversal despite being
        // the only way to open the video. Material + InkWell is focusable
        // and Enter/Space-activatable by default; the visible Stack
        // (thumbnail/play icon/duration badge) is excluded from semantics
        // so its own duration-label Text doesn't duplicate into this
        // node's label.
        child: Semantics(
          button: widget.onTap != null,
          label: widget.onTap == null ? videoName : playLabel,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onTap,
              child: ExcludeSemantics(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: AspectRatio(
                    aspectRatio: ratio,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Container(
                          color: theme.colorScheme.surfaceContainerHigh,
                        ),
                        if (widget.pending != null)
                          widget.pending!
                        else if ((widget.thumbnailUrl != null ||
                                widget.thumbnailFile != null) &&
                            !_thumbnailErrored)
                          BCMediaImage(
                            underlay: widget.placeholder,
                            onShown: widget.onShown,
                            url: widget.thumbnailUrl,
                            file: widget.thumbnailFile,
                            jobId: widget.jobId,
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) {
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                if (mounted)
                                  setState(() => _thumbnailErrored = true);
                              });
                              return const SizedBox.shrink();
                            },
                          )
                        else
                          BCIcon(
                            BCIcons.video,
                            size: 32,
                            color: theme.colorScheme.primary.withValues(
                              alpha: 0.6,
                            ),
                          ),
                        // Fixed on purpose: black scrim and white glyphs over a
                        // video thumbnail, whatever the theme.
                        Container(color: BCTokens.light.shadow.withValues(alpha: 66 / 255)),
                        Center(
                          child: BCIcon(
                            BCIcons.playCircle,
                            size: 48,
                            color: BCTokens.light.accInk,
                          ),
                        ),
                        if (durationSeconds != null)
                          Positioned(
                            right: 6,
                            bottom: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: BCTokens.space4,
                                vertical: BCTokens.space2,
                              ),
                              decoration: BoxDecoration(
                                color: BCTokens.light.shadow.withValues(alpha: 138 / 255),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                formatVideoDuration(durationSeconds),
                                style: TextStyle(
                                  color: BCTokens.light.accInk,
                                  fontSize: BCTokens.sizeMeta,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
