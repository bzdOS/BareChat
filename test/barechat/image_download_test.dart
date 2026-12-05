// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';

import 'package:barechat/barechat/features/image_download.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// Minimal fake so saveLocalFileToDisk's getDownloadsDirectory()/
/// getApplicationDocumentsDirectory() calls resolve to a real temp dir
/// instead of throwing "only available on macOS" under flutter_tester,
/// which has no real path_provider platform channel implementation.
class _FakePathProviderPlatform extends PathProviderPlatform {
  _FakePathProviderPlatform(this.dirPath);
  final String dirPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => dirPath;

  @override
  Future<String?> getDownloadsPath() async => dirPath;
}

void main() {
  // covers: REQ-MEDIA-022
  group('uniqueFileFor (REQ-MEDIA-022)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('bc_image_download_test');
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('returns the plain name when nothing collides', () {
      final file = uniqueFileFor(tmp.path, 'photo.jpg');
      expect(file.path, '${tmp.path}/photo.jpg');
    });

    test('increments the filename stem, not the suffix, on collision', () {
      File('${tmp.path}/photo.jpg').writeAsStringSync('one');
      final file = uniqueFileFor(tmp.path, 'photo.jpg');
      expect(file.path, '${tmp.path}/photo_1.jpg');
    });

    test('keeps incrementing past the first collision', () {
      File('${tmp.path}/photo.jpg').writeAsStringSync('one');
      File('${tmp.path}/photo_1.jpg').writeAsStringSync('two');
      File('${tmp.path}/photo_2.jpg').writeAsStringSync('three');
      final file = uniqueFileFor(tmp.path, 'photo.jpg');
      expect(file.path, '${tmp.path}/photo_3.jpg');
    });

    test('handles a filename with no extension', () {
      File('${tmp.path}/README').writeAsStringSync('one');
      final file = uniqueFileFor(tmp.path, 'README');
      expect(file.path, '${tmp.path}/README_1');
    });

    test('never produces "name.ext_1" or "name_ext.ext"', () {
      File('${tmp.path}/photo.jpg').writeAsStringSync('one');
      final file = uniqueFileFor(tmp.path, 'photo.jpg');
      expect(file.path, isNot(contains('.jpg_1')));
      expect(file.path, isNot(contains('_jpg.jpg')));
    });
  });

  // covers: REQ-MEDIA-013
  group('saveLocalFileToDisk for video (REQ-MEDIA-013)', () {
    // The "Download video" context-menu action (message_bubble.dart) now
    // routes an encrypted m.video's already-decrypted local path through
    // saveLocalFileToDisk the same way "Save file" already did for m.file —
    // this covers that the copy actually lands on disk with a sane name,
    // regardless of the source event's suggested filename.
    late Directory tmp;
    late File source;
    late PathProviderPlatform originalPlatform;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('bc_video_download_test');
      source = File('${tmp.path}/decrypted_source.bin')
        ..writeAsBytesSync([1, 2, 3, 4]);
      originalPlatform = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _FakePathProviderPlatform(tmp.path);
    });

    tearDown(() {
      PathProviderPlatform.instance = originalPlatform;
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('copies the decrypted video to a Documents-style dir using the '
        "event's suggested filename", () async {
      final saved = await saveLocalFileToDisk(
        source.path,
        extensionHint: '.mp4',
        suggestedName: 'holiday_clip.mp4',
      );
      expect(File(saved).existsSync(), isTrue);
      expect(File(saved).readAsBytesSync(), [1, 2, 3, 4]);
      expect(saved.endsWith('holiday_clip.mp4'), isTrue);
    });

    test('keeps a non-Latin suggested filename exactly', () async {
      final saved = await saveLocalFileToDisk(
        source.path,
        extensionHint: '.pdf',
        suggestedName: 'отчёт 2026.pdf',
      );
      expect(File(saved).existsSync(), isTrue);
      expect(saved.split('/').last, 'отчёт 2026.pdf');
    });

    test(
      'falls back to the extensionHint when no suggested name is known',
      () async {
        final saved = await saveLocalFileToDisk(
          source.path,
          extensionHint: '.mp4',
        );
        expect(File(saved).existsSync(), isTrue);
        expect(saved.endsWith('.mp4'), isTrue);
      },
    );
  });
}
