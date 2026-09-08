// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// START_VIDEO_THUMBNAILER
/// purpose: Extract a poster-frame thumbnail from a video before upload
/// (FC #518 — "upload video thumbnail on desktop") and probe the source
/// video's own width/height/duration, so the timeline card and fullscreen
/// player can size themselves at the correct aspect ratio (FC #1962)
/// instead of showing nothing while a video loads.
///
/// `video_thumbnail` only ships native code for Android and iOS; on other
/// platforms (and on any device where extraction fails for any reason —
/// corrupt file, unsupported codec, no plugin registered) [extractVideoThumbnail]
/// fails soft and returns null so the caller can still send the video
/// without a poster frame, mirroring [ExifStripper.strip]'s null-on-failure
/// convention.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';
import 'package:video_thumbnail/video_thumbnail.dart' as vt;

/// A generated poster frame plus the pixel dimensions it was decoded at.
class VideoThumbnailResult {
  final Uint8List bytes;
  final String mimeType;
  final int width;
  final int height;
  const VideoThumbnailResult({
    required this.bytes,
    required this.mimeType,
    required this.width,
    required this.height,
  });
}

/// The source video's own dimensions and length, independent of any
/// thumbnail — used for the Matrix `info.w`/`info.h`/`info.duration` fields.
class VideoMetadata {
  final int width;
  final int height;
  final int durationMs;
  const VideoMetadata({
    required this.width,
    required this.height,
    required this.durationMs,
  });
}

/// Extract a JPEG poster frame from the video at [videoPath]. Returns null
/// on any failure rather than throwing, so a video upload never fails just
/// because a thumbnail couldn't be produced.
Future<VideoThumbnailResult?> extractVideoThumbnail(
  String videoPath, {
  int maxWidth = 480,
  int quality = 70,
}) async {
  try {
    final bytes = await vt.VideoThumbnail.thumbnailData(
      video: videoPath,
      imageFormat: vt.ImageFormat.JPEG,
      maxWidth: maxWidth,
      quality: quality,
    );
    if (bytes == null || bytes.isEmpty) return null;
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final width = frame.image.width;
    final height = frame.image.height;
    frame.image.dispose();
    codec.dispose();
    if (width <= 0 || height <= 0) return null;
    return VideoThumbnailResult(
      bytes: bytes,
      mimeType: 'image/jpeg',
      width: width,
      height: height,
    );
  } catch (_) {
    return null;
  }
}

/// Read the source video's width/height/duration by briefly initializing a
/// [VideoPlayerController] on the local file — this never renders a frame
/// to screen, it only reads the metadata the platform decoder reports.
/// Not attempted on web (no [File] support) or wherever `video_player` has
/// no platform backend (Linux, Windows); returns null on any failure.
Future<VideoMetadata?> probeVideoMetadata(String videoPath) async {
  if (kIsWeb) return null;
  VideoPlayerController? controller;
  try {
    controller = VideoPlayerController.file(File(videoPath));
    await controller.initialize();
    final size = controller.value.size;
    final duration = controller.value.duration;
    if (size.width <= 0 || size.height <= 0) return null;
    return VideoMetadata(
      width: size.width.round(),
      height: size.height.round(),
      durationMs: duration.inMilliseconds,
    );
  } catch (_) {
    return null;
  } finally {
    await controller?.dispose();
  }
}

/// Aspect ratio (width / height) for a video, preferring real dimensions
/// and falling back to 16:9 so a message with no metadata still lays out
/// sensibly (FC #1962) instead of collapsing to zero or squeezing square.
double videoAspectRatioOf(num? width, num? height) {
  if (width != null && height != null && width > 0 && height > 0) {
    return width / height;
  }
  return 16 / 9;
}

/// A duration in whole seconds as 'M:SS' (e.g. 125 -> '2:05'), used for the
/// video card's duration badge and the fullscreen player's time labels.
String formatVideoDuration(int totalSeconds) {
  final clamped = totalSeconds < 0 ? 0 : totalSeconds;
  final m = clamped ~/ 60;
  final s = clamped % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}
