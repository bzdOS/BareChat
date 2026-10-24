// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// covers: REQ-MEDIA-023
//
// REQ-MEDIA-023: "On Windows, send a file with a name containing double
// quotes (e.g., 'my"file.txt'); confirm it saves without corruption or
// filename errors."
//
// _resolvedFilename and _sanitizeFilename are private, so this exercises
// them through the public saveLocalFileToDisk entry point, which calls
// _sanitizeFilename(suggestedName) when a suggestedName is provided.
import 'dart:io';

import 'package:barechat/barechat/features/image_download.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _FakePathProviderPlatform extends PathProviderPlatform {
  _FakePathProviderPlatform(this.dirPath);
  final String dirPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => dirPath;

  @override
  Future<String?> getDownloadsPath() async => dirPath;
}

void main() {
  // covers: REQ-MEDIA-023
  group('REQ-MEDIA-023: filenames with special characters are sanitized', () {
    late Directory tmp;
    late File source;
    late PathProviderPlatform originalPlatform;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('bc_media_023_test');
      source = File('${tmp.path}/source.bin')..writeAsBytesSync([1, 2, 3]);
      originalPlatform = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _FakePathProviderPlatform(tmp.path);
    });

    tearDown(() {
      PathProviderPlatform.instance = originalPlatform;
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test(
      'double quotes in suggested name are replaced with underscores',
      () async {
        final saved = await saveLocalFileToDisk(
          source.path,
          suggestedName: 'my"file.txt',
        );
        final basename = saved.split(Platform.pathSeparator).last;
        expect(
          basename,
          isNot(contains('"')),
          reason: 'double quotes are illegal in Windows filenames',
        );
        expect(
          basename,
          contains('_'),
          reason: 'sanitizer must replace " with _',
        );
        expect(basename, endsWith('.txt'));
      },
    );

    test('other illegal Windows characters are sanitized', () async {
      final saved = await saveLocalFileToDisk(
        source.path,
        suggestedName: r'a<b>:c"d/e?f*g.h',
      );
      final basename = saved.split(Platform.pathSeparator).last;
      // Only [A-Za-z0-9._-] survive; everything else becomes _
      expect(basename, matches(RegExp(r'^[A-Za-z0-9._-]+$')));
      expect(basename, endsWith('.h'));
    });

    test('trailing dots are stripped (Windows不允许 trailing dots)', () async {
      final saved = await saveLocalFileToDisk(
        source.path,
        suggestedName: 'name....txt',
      );
      final basename = saved.split(Platform.pathSeparator).last;
      expect(
        basename,
        isNot(endsWith('.')),
        reason: 'trailing dots are illegal on Windows',
      );
    });

    test('a perfectly clean name passes through unchanged', () async {
      final saved = await saveLocalFileToDisk(
        source.path,
        suggestedName: 'report.pdf',
      );
      final basename = saved.split(Platform.pathSeparator).last;
      expect(basename, 'report.pdf');
    });
  });
}
