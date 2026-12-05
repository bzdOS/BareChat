// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Video note ("video circle", REQ-MEDIA-071): wire shape, content
/// builder and the camera-support gate. A video note is an ordinary Matrix
/// `m.video` (so any other client shows a normal video) that additionally
/// carries `org.barechat.video_note: true` and a square `info`.
library;

import 'dart:typed_data';

import 'package:barechat/barechat/features/video_thumbnailer.dart';
import 'package:image_picker/image_picker.dart';

/// Content key marking an `m.video` as a video note. Shared with bc_console.
const String videoNoteContentKey = 'org.barechat.video_note';

/// Body (file name) of every video note.
const String videoNoteBody = 'video-note.mp4';

/// Longest recording the camera is asked for.
const Duration videoNoteMaxDuration = Duration(seconds: 60);

/// True when [content] (an event's `content` map) is a video note.
bool isVideoNoteContent(Map<String, dynamic>? content) =>
    content?[videoNoteContentKey] == true;

/// The camera path is only offered where it can work (REQ-MEDIA-052: a
/// desktop without a camera delegate throws on `ImageSource.camera`).
bool videoNoteSupported([ImagePicker? picker]) =>
    (picker ?? ImagePicker()).supportsImageSource(ImageSource.camera);

/// Everything needed to send one recorded video note.
class VideoNoteSend {
  final Uint8List bytes;
  final String mimeType;

  /// Side of the square display crop: min(w, h) of the recording, or null
  /// when the dimensions are unknown.
  final int? side;
  final int? durationMs;
  final VideoThumbnailResult? thumbnail;

  const VideoNoteSend({
    required this.bytes,
    required this.mimeType,
    this.side,
    this.durationMs,
    this.thumbnail,
  });

  String get filename => videoNoteBody;

  /// Builds from a recording's bytes and the probed [metadata]; `w == h`
  /// is min(w, h). No transcoding: the circle is a display crop.
  factory VideoNoteSend.from({
    required Uint8List bytes,
    String? mimeType,
    VideoMetadata? metadata,
    VideoThumbnailResult? thumbnail,
  }) {
    final m = metadata;
    return VideoNoteSend(
      bytes: bytes,
      mimeType: (mimeType == null || !mimeType.startsWith('video/'))
          ? 'video/mp4'
          : mimeType,
      side: m == null
          ? null
          : (m.width < m.height ? m.width : m.height),
      durationMs: m?.durationMs,
      thumbnail: thumbnail,
    );
  }

  /// The Matrix message content this send is meant to produce on the wire
  /// (the unencrypted shape; the url/file part is added by the upload).
  Map<String, dynamic> toContent() => {
        'msgtype': 'm.video',
        'body': videoNoteBody,
        videoNoteContentKey: true,
        'info': {
          'mimetype': mimeType,
          'size': bytes.length,
          if (side != null) 'w': side,
          if (side != null) 'h': side,
          'duration': ?durationMs,
        },
      };
}

/// Records one video note from the front camera. Null when the user
/// cancelled. Thumbnail and metadata are best effort, like a normal video.
Future<VideoNoteSend?> recordVideoNote({
  ImagePicker? picker,
  Future<VideoThumbnailResult?> Function(String path)? thumbnailOf,
  Future<VideoMetadata?> Function(String path)? metadataOf,
}) async {
  final file = await (picker ?? ImagePicker()).pickVideo(
    source: ImageSource.camera,
    preferredCameraDevice: CameraDevice.front,
    maxDuration: videoNoteMaxDuration,
  );
  if (file == null) return null;
  final bytes = await file.readAsBytes();
  final path = file.path;
  final thumb = path.isEmpty
      ? null
      : await (thumbnailOf ?? extractVideoThumbnail)(path);
  final meta = path.isEmpty
      ? null
      : await (metadataOf ?? probeVideoMetadata)(path);
  return VideoNoteSend.from(
    bytes: bytes,
    mimeType: file.mimeType,
    metadata: meta,
    thumbnail: thumb,
  );
}
