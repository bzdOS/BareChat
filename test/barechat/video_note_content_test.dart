// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-071: the video note content builder and the camera gate.
import 'dart:typed_data';

import 'package:barechat/barechat/features/video_note.dart';
import 'package:barechat/barechat/features/video_thumbnailer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

class _Picker extends ImagePickerPlatform {
  _Picker({this.camera = true, this.file});
  final bool camera;
  final XFile? file;
  ImageSource? source;
  CameraDevice? device;
  Duration? max;

  @override
  bool supportsImageSource(ImageSource source) =>
      source != ImageSource.camera || camera;

  @override
  Future<XFile?> getVideo({
    required ImageSource source,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    Duration? maxDuration,
  }) async {
    this.source = source;
    device = preferredCameraDevice;
    max = maxDuration;
    return file;
  }
}

void main() {
  // covers: REQ-MEDIA-071
  test('content has the flag, a square info, the fixed body and mimetype', () {
    final n = VideoNoteSend.from(
      bytes: Uint8List(10),
      mimeType: 'video/mp4',
      metadata: const VideoMetadata(width: 1080, height: 720, durationMs: 4200),
    );
    final c = n.toContent();
    expect(c['msgtype'], 'm.video');
    expect(c[videoNoteContentKey], isTrue);
    expect(videoNoteContentKey, 'org.barechat.video_note');
    expect(c['body'], 'video-note.mp4');
    final info = c['info'] as Map;
    expect(info['w'], 720);
    expect(info['h'], 720);
    expect(info['duration'], 4200);
    expect(info['mimetype'], 'video/mp4');
    expect(isVideoNoteContent(c), isTrue);
    expect(isVideoNoteContent({'msgtype': 'm.video'}), isFalse);
  });

  test('portrait recording is cropped to its width; unknown mime defaults', () {
    final n = VideoNoteSend.from(
      bytes: Uint8List(1),
      mimeType: null,
      metadata: const VideoMetadata(width: 480, height: 640, durationMs: 1),
    );
    expect(n.side, 480);
    expect(n.mimeType, 'video/mp4');
    final none = VideoNoteSend.from(bytes: Uint8List(1));
    expect((none.toContent()['info'] as Map).containsKey('w'), isFalse);
  });

  test('recording asks for the front camera, 60 s, camera source', () async {
    final platform = _Picker(file: XFile.fromData(Uint8List(3), path: ''));
    ImagePickerPlatform.instance = platform;
    final n = await recordVideoNote(
      thumbnailOf: (_) async => null,
      metadataOf: (_) async => null,
    );
    expect(n, isNotNull);
    expect(platform.source, ImageSource.camera);
    expect(platform.device, CameraDevice.front);
    expect(platform.max, const Duration(seconds: 60));
  });

  test('a cancelled recording yields null', () async {
    ImagePickerPlatform.instance = _Picker();
    expect(await recordVideoNote(), isNull);
  });

  test('videoNoteSupported follows the picker', () {
    ImagePickerPlatform.instance = _Picker(camera: false);
    expect(videoNoteSupported(), isFalse);
    ImagePickerPlatform.instance = _Picker(camera: true);
    expect(videoNoteSupported(), isTrue);
  });
}
