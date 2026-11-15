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
/// corrupt file, unsupported codec, no plugin registered) it fails, and
/// [extractVideoThumbnail] falls back to shelling out to a system `ffmpeg`
/// binary (REQ-MEDIA-040) if one happens to be on PATH — real extraction,
/// not bundled, so it only helps desktop installs that already have ffmpeg
/// available. If that also isn't possible, this fails soft and returns null
/// so the caller can still send the video without a poster frame, mirroring
/// [ExifStripper.strip]'s null-on-failure convention.
// END_VIDEO_THUMBNAILER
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
  Uint8List? bytes;
  try {
    bytes = await vt.VideoThumbnail.thumbnailData(
      video: videoPath,
      imageFormat: vt.ImageFormat.JPEG,
      maxWidth: maxWidth,
      quality: quality,
    );
  } catch (_) {
    bytes = null;
  }
  final decoded = await _decodeThumbnailBytes(bytes);
  if (decoded != null) return decoded;
  // `video_thumbnail` has no Linux/Windows/macOS platform implementation at
  // all (throws MissingPluginException there, or on some hosts just returns
  // null) — try a system `ffmpeg` binary as a fallback so desktop installs
  // that already have one on PATH still get a real poster frame.
  return _extractViaSystemFfmpeg(
    videoPath,
    maxWidth: maxWidth,
    quality: quality,
  );
}

/// Decode raw image bytes (from either extraction path) and read back the
/// dimensions the codec actually decoded, rather than trusting anything the
/// extractor claims — a corrupt or truncated file can produce bytes that
/// aren't a valid image at all, which must also fail soft to null.
Future<VideoThumbnailResult?> _decodeThumbnailBytes(Uint8List? bytes) async {
  if (bytes == null || bytes.isEmpty) return null;
  try {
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

/// Extract a single JPEG frame by piping `ffmpeg`'s stdout directly (no
/// temp file), scaled down to [maxWidth] (never upscaled). Only attempted
/// on desktop platforms where dart:io Process is meaningful; returns null
/// on web, on mobile, when ffmpeg isn't on PATH, on a corrupt/empty input,
/// or if the process doesn't finish within a short timeout — matching
/// [extractVideoThumbnail]'s existing "never throw, just no thumbnail"
/// contract.
Future<VideoThumbnailResult?> _extractViaSystemFfmpeg(
  String videoPath, {
  required int maxWidth,
  required int quality,
}) async {
  if (kIsWeb) return null;
  if (!(Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
    return null;
  }
  Process? process;
  try {
    // ffmpeg's mjpeg quality scale is inverted (2=best, 31=worst) versus
    // the 0-100 "higher is better" `quality` this function takes.
    final qv = (2 + (100 - quality.clamp(0, 100)) * 29 / 100).round().clamp(
      2,
      31,
    );
    process = await Process.start('ffmpeg', [
      '-v',
      'error',
      '-y',
      '-i',
      videoPath,
      '-frames:v',
      '1',
      '-vf',
      "scale='min(iw,$maxWidth)':-2",
      '-q:v',
      '$qv',
      '-f',
      'image2pipe',
      '-vcodec',
      'mjpeg',
      'pipe:1',
    ]);
    await process.stdin.close();
    final stdoutFuture = process.stdout.expand((chunk) => chunk).toList();
    // Drain stderr concurrently so ffmpeg never blocks on a full pipe if it
    // has a lot to say (e.g. about a truly malformed input).
    final stderrDrain = process.stderr.drain<void>();
    final exitCode = await process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        process?.kill();
        return -1;
      },
    );
    await stderrDrain;
    if (exitCode != 0) return null;
    final bytes = await stdoutFuture;
    if (bytes.isEmpty) return null;
    return _decodeThumbnailBytes(Uint8List.fromList(bytes));
  } catch (_) {
    // ffmpeg not on PATH (ProcessException), or any other unexpected
    // failure — same "no thumbnail" outcome as every other failure mode.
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
