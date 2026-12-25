// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_VIDEO_PARTS
/// purpose: Source, poster, size and playback entry of a video message.
// END_BUBBLE_VIDEO_PARTS
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'dart:async';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/outgoing_preview.dart';
import 'package:barechat/barechat/features/video_thumbnailer.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/features/video_note.dart' show isVideoNoteContent;
import 'package:barechat/barechat/ui/widgets/video_note_bubble.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:barechat/barechat/ui/widgets/bubble/image_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/pending_media.dart';
import 'package:barechat/barechat/ui/widgets/bubble/video_content.dart';
import 'package:barechat/barechat/ui/widgets/bubble/video_platform.dart';

/// Seconds from the video `info.duration` (ms), or null when absent —
/// used to append a '· Ns' label to the video caption.
int? videoDurationSeconds(BCEvent event) {
  final info = event.content?['info'];
  if (info is Map && info['duration'] is num) {
    return (info['duration'] as num) ~/ 1000;
  }
  return null;
}

extension BubbleVideoParts on BCMessageBubbleInputs {
  /// Open the video content URL in the external browser. This is the
  /// fallback used on platforms with no `video_player` backend (Linux,
  /// Windows — see [inAppVideoAvailable]); everywhere else the fullscreen
  /// in-app player is used instead (FC #667, #916, #979, #1809).
  ///
  /// For an encrypted video there is no plaintext URL to open — the OS's
  /// default player can't decrypt a `content.file` attachment — so this
  /// decrypts to a local temp file first (same EncryptedMediaCache path the
  /// in-app player uses) and opens that instead.
  Future<void> _openVideo() async {
    final videoFile = _videoFile();
    final uri = videoFile != null
        ? await EncryptedMediaCache.resolve(
            event.id,
            videoFile,
          ).then((path) => path != null ? Uri.file(path) : null)
        : Uri.parse(resolveMxc(event.content?['url']?.toString() ?? ''));
    if (uri != null && await canLaunchUrl(uri)) await launchUrl(uri);
  }

  /// Resolved poster-frame URL for an `m.video` message (FC #518), or null
  /// when the sender didn't attach one (older client, or a platform without
  /// a thumbnail extractor).
  String? _videoThumbnailUrl() {
    final info = event.content?['info'];
    final thumb = info is Map ? info['thumbnail_url']?.toString() : null;
    if (thumb == null || thumb.isEmpty) return null;
    return resolveMxc(thumb);
  }

  /// Encrypted counterpart of [_videoThumbnailUrl] — `info.thumbnail_file`
  /// instead of `info.thumbnail_url` (see BCMessageBubble.imageFile's doc
  /// comment; same plain-vs-encrypted split, just for the poster frame).
  Map<String, dynamic>? _videoThumbnailFile() {
    final info = event.content?['info'];
    final file = info is Map ? info['thumbnail_file'] : null;
    return file is Map ? Map<String, dynamic>.from(file) : null;
  }

  /// The video's own encrypted-attachment file object (`content.file`), or
  /// null for a plain (or non-video) message.
  Map<String, dynamic>? _videoFile() {
    if (event.messageType != 'm.video') return null;
    final file = event.content?['file'];
    return file is Map ? Map<String, dynamic>.from(file) : null;
  }

  /// Aspect ratio for the video card/player: prefers the video's own
  /// `info.w`/`info.h`, falls back to the thumbnail's own dimensions, and
  /// finally to 16:9 so a message with no metadata still lays out sensibly
  /// (FC #1962).
  double _videoAspectRatio() {
    final info = event.content?['info'];
    if (info is Map) {
      final w = info['w'];
      final h = info['h'];
      if (w is num && h is num) return videoAspectRatioOf(w, h);
      final thumbInfo = info['thumbnail_info'];
      if (thumbInfo is Map) {
        final tw = thumbInfo['w'];
        final th = thumbInfo['h'];
        if (tw is num && th is num) return videoAspectRatioOf(tw, th);
      }
    }
    return videoAspectRatioOf(null, null);
  }

  /// Open the in-app fullscreen player when supported, otherwise fall back
  /// to the external launch used before this platform had one.
  void _openVideoFullscreen(BuildContext context) {
    if (!inAppVideoAvailable ||
        webmNeedsFallback(appleVideoBackend, event)) {
      _openVideo();
      return;
    }
    final videoFile = _videoFile();
    context.push(
      '/bc/video',
      extra: {
        if (videoFile == null)
          'url': resolveMxc(event.content?['url']?.toString() ?? ''),
        'file': videoFile,
        'jobId': event.id,
        'aspectRatio': _videoAspectRatio(),
      },
    );
  }

  /// An m.video message: poster, name, size.
  Widget videoBody({required ThemeData theme, required String fileMeta, required Widget? videoContent}) =>
      Column(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          videoContent!,
          // The file name, as the image bubble
          // draws its alt line; not for notes.
          if (!isVideoNoteContent(event.content) &&
              imageAltText() != null) ...[
            const SizedBox(height: 2),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: BCTokens.space8,
              ),
              child: Text(
                imageAltText()!,
                style: TextStyle(
                  fontSize: BCTokens.sizeMeta,
                  color: theme
                      .colorScheme
                      .onSurfaceVariant,
                ),
              ),
            ),
          ],
          if (fileMeta.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              fileMeta,
              style: TextStyle(
                fontSize: BCTokens.sizeMeta,
                color: outgoing
                    ? theme.colorScheme.onPrimary
                          .withValues(alpha: 0.7)
                    : theme
                          .colorScheme
                          .onSurfaceVariant,
              ),
            ),
          ],
        ],
      );

  /// The poster or video-note widget, or null for other kinds.
  Widget? videoContentFor(BuildContext context) =>
      event.messageType == 'm.video' && isPendingMedia(event)
          ? VideoContent(
              pending: PendingPicture(
                event: event,
                fallback: const PendingPosterMissing(),
              ),
              thumbnailUrl: null,
              aspectRatio: _videoAspectRatio(),
              durationSeconds: videoDurationSeconds(event),
              onTap: null,
              name: imageAltText(),
            )
          : event.messageType == 'm.video' &&
              isVideoNoteContent(event.content)
          ? VideoNoteBubble(
              videoUrl: _videoFile() == null
                  ? resolveMxc(event.content?['url']?.toString() ?? '')
                  : null,
              videoFile: _videoFile(),
              jobId: event.id,
              thumbnailUrl: _videoThumbnailUrl(),
              thumbnailFile: _videoThumbnailFile(),
              durationSeconds: videoDurationSeconds(event),
            )
          : event.messageType == 'm.video'
          ? VideoContent(
              placeholder: OutgoingPreview.of(event),
              onShown: () => OutgoingPreview.release(event),
              thumbnailUrl: _videoThumbnailUrl(),
              thumbnailFile: _videoThumbnailFile(),
              jobId: '${event.id}:thumb',
              aspectRatio: _videoAspectRatio(),
              durationSeconds: videoDurationSeconds(event),
              onTap: () => _openVideoFullscreen(context),
              name: imageAltText(),
              autoLoad: autoLoadImage,
            )
          : null;
}
