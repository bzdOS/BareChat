// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Fixtures of the media schema scenarios (send-file, send-image, receive-*),
// run by test/barechat/schema_scenarios_test.dart: files with known bytes, the
// fake pickers that hand them to the app, and a sha256 helper. The expected
// hashes in schema/barechat.xml are computed from these bytes independently
// (python3 hashlib), never by this file.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:file_picker/file_picker.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

/// Two JPEGs with an EXIF block (camera make, orientation): kept byte for byte
/// when an image is sent as an original.
final Uint8List photo1Bytes = base64Decode(
    '/9j/4AAQSkZJRgABAQAAAQABAAD/4QA8RXhpZgAATU0AKgAAAAgAAgEPAAIAAAANAAAAJgES'
    'AAMAAAABAAYAAAAAAABCYXJlQ2hhdENhbUEAAP/bAEMABgQFBgUEBgYFBgcHBggKEAoKCQkK'
    'FA4PDBAXFBgYFxQWFhodJR8aGyMcFhYgLCAjJicpKikZHy0wLSgwJSgpKP/bAEMBBwcHCggK'
    'EwoKEygaFhooKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgo'
    'KCgoKP/AABEIAAwAEAMBIgACEQEDEQH/xAAfAAABBQEBAQEBAQAAAAAAAAAAAQIDBAUGBwgJ'
    'Cgv/xAC1EAACAQMDAgQDBQUEBAAAAX0BAgMABBEFEiExQQYTUWEHInEUMoGRoQgjQrHBFVLR'
    '8CQzYnKCCQoWFxgZGiUmJygpKjQ1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2'
    'd3h5eoOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX'
    '2Nna4eLj5OXm5+jp6vHy8/T19vf4+fr/xAAfAQADAQEBAQEBAQEBAAAAAAAAAQIDBAUGBwgJ'
    'Cgv/xAC1EQACAQIEBAMEBwUEBAABAncAAQIDEQQFITEGEkFRB2FxEyIygQgUQpGhscEJIzNS'
    '8BVictEKFiQ04SXxFxgZGiYnKCkqNTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1'
    'dnd4eXqCg4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV'
    '1tfY2dri4+Tl5ufo6ery8/T19vf4+fr/2gAMAwEAAhEDEQA/AOAooor54/YT/9k=');
final Uint8List photo2Bytes = base64Decode(
    '/9j/4AAQSkZJRgABAQAAAQABAAD/4QA8RXhpZgAATU0AKgAAAAgAAgEPAAIAAAANAAAAJgES'
    'AAMAAAABAAMAAAAAAABCYXJlQ2hhdENhbUIAAP/bAEMABgQFBgUEBgYFBgcHBggKEAoKCQkK'
    'FA4PDBAXFBgYFxQWFhodJR8aGyMcFhYgLCAjJicpKikZHy0wLSgwJSgpKP/bAEMBBwcHCggK'
    'EwoKEygaFhooKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgo'
    'KCgoKP/AABEIAAwAEAMBIgACEQEDEQH/xAAfAAABBQEBAQEBAQAAAAAAAAAAAQIDBAUGBwgJ'
    'Cgv/xAC1EAACAQMDAgQDBQUEBAAAAX0BAgMABBEFEiExQQYTUWEHInEUMoGRoQgjQrHBFVLR'
    '8CQzYnKCCQoWFxgZGiUmJygpKjQ1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2'
    'd3h5eoOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX'
    '2Nna4eLj5OXm5+jp6vHy8/T19vf4+fr/xAAfAQADAQEBAQEBAQEBAAAAAAAAAQIDBAUGBwgJ'
    'Cgv/xAC1EQACAQIEBAMEBwUEBAABAncAAQIDEQQFITEGEkFRB2FxEyIygQgUQpGhscEJIzNS'
    '8BVictEKFiQ04SXxFxgZGiYnKCkqNTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1'
    'dnd4eXqCg4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV'
    '1tfY2dri4+Tl5ufo6ery8/T19vf4+fr/2gAMAwEAAhEDEQA/APFqKKK/YTzz/9k=');

/// An 8x8 PNG: the picture the stub core "decrypts" for a sticker.
final Uint8List stickerBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAFklEQVR4nGNkWMDwnwEPYMIn'
    'OXwUAACwEwGv7UnKNAAAAABJRU5ErkJggg==');

/// A document with a Cyrillic name: a PDF header, Cyrillic text, 1 KiB of all byte values.
final Uint8List reportBytes = Uint8List.fromList([
  ...utf8.encode('%PDF-1.4\n% Отчёт за 2026 год\n'),
  for (var i = 0; i < 4; i++) ...List<int>.generate(256, (j) => j),
  ...utf8.encode('%%EOF\n'),
]);

/// A recording from the front camera (the video note): an mp4 `ftyp` box and
/// 2 KiB of all byte values.
final Uint8List videoNoteBytes = Uint8List.fromList([
  0, 0, 0, 0x18, ...ascii.encode('ftypisom'), 0, 0, 2, 0, ...ascii.encode('isomiso2'),
  for (var i = 0; i < 8; i++) ...List<int>.generate(256, (j) => j),
]);

/// n bytes of the repeating 0..250 range: the same file the console driver's
/// FIXTURES builds (tool/scenario/headless_runner.py), never a random source.
Uint8List _pattern(int n) {
  final b = Uint8List(n);
  for (var i = 0; i < n; i++) {
    b[i] = i % 251;
  }
  return b;
}

/// A plain archive: a zip signature, a text, 4 x all byte values and an end record.
final Uint8List archiveBytes = Uint8List.fromList([
  ...ascii.encode('PK\u0003\u0004media fixture archive\n'),
  for (var i = 0; i < 4; i++) ...List<int>.generate(256, (j) => j),
  ...ascii.encode('PK\u0005\u0006'),
]);

/// A text file with a Cyrillic name and content.
final Uint8List nonlatinBytes = Uint8List.fromList([
  ...utf8.encode('файл отчёт\n'),
  for (var i = 0; i < 2; i++) ...List<int>.generate(256, (j) => j),
]);

final Uint8List voiceBytes = _pattern(2048);
final Uint8List largeBytes = _pattern(4 * 1024 * 1024);

/// What the fake pickers can hand over, by file name.
final Map<String, Uint8List> pickableFiles = {
  'отчёт 2026.pdf': reportBytes,
  'photo1.jpg': photo1Bytes,
  'photo2.jpg': photo2Bytes,
  'smile.png': stickerBytes,
  'note.mp4': videoNoteBytes,
  'archive.zip': archiveBytes,
  'файл отчёт.txt': nonlatinBytes,
  'clip.mp4': videoNoteBytes,
  'voice.ogg': voiceBytes,
  'large.bin': largeBytes,
};

String sha256Hex(List<int> bytes) => crypto.sha256.convert(bytes).toString();

/// What the next pick returns (set by the arm-picker step).
class PickerArm {
  List<String> files = const [];
  List<String> media = const [];

  /// What the camera records next (a video note); empty = the user cancelled.
  List<String> camera = const [];
}

Uint8List _bytesOf(String name) {
  final b = pickableFiles[name];
  if (b == null) throw StateError('no fixture bytes for "$name"');
  return b;
}

/// The document picker: returns the armed files, with their bytes.
class ArmedFilePicker extends FilePicker {
  ArmedFilePicker(this.arm);
  final PickerArm arm;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    if (arm.files.isEmpty) return null;
    // "~hang": the files never arrive, as while a large video is being copied.
    if (arm.files.first == '~hang') return Completer<FilePickerResult?>().future;
    return FilePickerResult([
      for (final n in arm.files)
        PlatformFile(name: n, size: _bytesOf(n).length, bytes: _bytesOf(n)),
    ]);
  }
}

/// The photo-and-video picker: returns the armed media in one go.
class ArmedImagePicker extends ImagePickerPlatform {
  ArmedImagePicker(this.arm);
  final PickerArm arm;
  @override
  Future<LostDataResponse> getLostData() async => LostDataResponse.empty();
  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) async => [
    for (final n in arm.media) _NamedXFile(_bytesOf(n), n),
  ];

  /// The camera: a video recorded from the front camera is the armed file;
  /// a request for the rear camera or the gallery fails the scenario.
  @override
  Future<XFile?> getVideo({
    required ImageSource source,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    Duration? maxDuration,
  }) async {
    if (source != ImageSource.camera || preferredCameraDevice != CameraDevice.front) {
      throw StateError('getVideo: want the front camera, got $source $preferredCameraDevice');
    }
    if (arm.camera.isEmpty) return null;
    final n = arm.camera.first;
    return _NamedXFile(_bytesOf(n), n);
  }
}

/// `XFile.fromData` ignores `name` on dart:io (cross_file 0.3.5), which would
/// stage every picked item with an empty filename; this keeps the name.
class _NamedXFile extends XFile {
  final String _name;
  _NamedXFile(Uint8List bytes, this._name) : super.fromData(bytes);
  @override
  String get name => _name;
}
