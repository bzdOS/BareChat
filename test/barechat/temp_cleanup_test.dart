// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';

import 'package:barechat/barechat/features/temp_cleanup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-MEDIA-031
  group('TempCleanup.pruneNotificationAvatars (REQ-MEDIA-031)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('bc_temp_cleanup_test');
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('removes a stale bc_avatar_*.jpg file', () async {
      final file = File('${tmp.path}/bc_avatar_12345.jpg')
        ..writeAsStringSync('x');
      file.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 30)),
      );

      final removed = await TempCleanup.pruneNotificationAvatars(
        tmp,
        maxAge: const Duration(days: 7),
      );

      expect(removed, 1);
      expect(file.existsSync(), isFalse);
    });

    test('leaves a fresh bc_avatar_*.jpg file alone', () async {
      final file = File('${tmp.path}/bc_avatar_67890.jpg')
        ..writeAsStringSync('x');

      final removed = await TempCleanup.pruneNotificationAvatars(
        tmp,
        maxAge: const Duration(days: 7),
      );

      expect(removed, 0);
      expect(file.existsSync(), isTrue);
    });

    test('does not touch unrelated files, even stale ones', () async {
      final unrelated = File('${tmp.path}/some_other_file.jpg')
        ..writeAsStringSync('x');
      unrelated.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 30)),
      );

      final removed = await TempCleanup.pruneNotificationAvatars(
        tmp,
        maxAge: const Duration(days: 7),
      );

      expect(removed, 0);
      expect(unrelated.existsSync(), isTrue);
    });

    test('handles a negative room-id hash in the filename', () async {
      final file = File('${tmp.path}/bc_avatar_-42.jpg')
        ..writeAsStringSync('x');
      file.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 30)),
      );

      final removed = await TempCleanup.pruneNotificationAvatars(
        tmp,
        maxAge: const Duration(days: 7),
      );

      expect(removed, 1);
      expect(file.existsSync(), isFalse);
    });

    test('never throws for a directory that does not exist', () async {
      final missing = Directory('${tmp.path}/does_not_exist');
      final removed = await TempCleanup.pruneNotificationAvatars(missing);
      expect(removed, 0);
    });
  });

  group('TempCleanup.openedDir', () {
    late Directory home;
    setUp(() {
      home = Directory.systemTemp.createTempSync('bc_opened_dir_test');
    });
    tearDown(() async {
      await TempCleanup.forgetOpened();
      home.deleteSync(recursive: true);
    });

    test('the caches the system cleared while the app runs', () async {
      final caches = Directory('${home.path}/caches')..createSync();
      final first = await TempCleanup.openedDir(caches);
      caches.deleteSync(recursive: true);
      final second = await TempCleanup.openedDir(caches);
      expect(second.path, isNot(first.path));
      expect(second.existsSync(), isTrue);
      expect((await TempCleanup.openedDir(caches)).path, second.path);
    });

    test('a failure is not remembered', () async {
      final place = '${home.path}/taken';
      final inTheWay = File(place)..writeAsStringSync('x');
      await expectLater(
        TempCleanup.openedDir(Directory(place)),
        throwsA(isA<FileSystemException>()),
      );
      inTheWay.deleteSync();
      final dir = await TempCleanup.openedDir(Directory(place));
      expect(dir.existsSync(), isTrue);
    });
  });
}
