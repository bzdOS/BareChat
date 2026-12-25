// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// the paths and the pipe are those of the systems the share sheet exists on
@TestOn('linux || mac-os')
library;

import 'dart:io';

import 'package:barechat/barechat/features/incoming_share.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import 'support/fake_app_container.dart';

void main() {
  late Directory root;
  late String app;

  setUp(() {
    root = shareTestDir('incoming_share_');
    addTearDown(() => root.deleteSync(recursive: true));
    app = fakeAppContainer(root);
  });

  String file(String path) =>
      (File(path)..createSync(recursive: true)).resolveSymbolicLinksSync();

  Future<void> refused(String path) => expectLater(
    readableSharedPath(path),
    throwsA(isA<FileSystemException>()),
    reason: path,
  );

  test('a shared copy and a file of another app are read', () async {
    final copy = file('$app/cache/shared_in/x/a.jpg');
    final inbox = file('$app/app_flutter/Inbox/b.pdf');
    final other = file('${root.path}/elsewhere/c.txt');
    for (final path in [copy, inbox, other]) {
      expect(await readableSharedPath(path), path);
    }
  });

  test('the app\'s own files are not, by any way of naming them', () async {
    file('$app/files/session.json');
    file('$app/app_flutter/store.db');
    await refused('$app/files/session.json');
    await refused('$app/app_flutter/store.db');
    await refused('$app/cache/shared_in/../../files/session.json');
    Link('$app/cache/shared_in/link').createSync('$app/files/session.json');
    await refused('$app/cache/shared_in/link');
    Link('${root.path}/outside').createSync('$app/files');
    await refused('${root.path}/outside/session.json');
  });

  test('the app\'s directory on a shared volume is its own too', () async {
    await refused(file('${root.path}/Android/data/app/files/Download/a'));
    final other = file('${root.path}/Android/data/other/files/a');
    expect(await readableSharedPath(other), other);
  });

  test('a pipe, a device and what is under /proc are not read', () async {
    final pipe = '${root.path}/pipe';
    expect(Process.runSync('mkfifo', [pipe]).exitCode, 0);
    for (final path in [pipe, '/dev/zero', '/proc/self/environ', root.path]) {
      await refused(path);
    }
  });

  SharedMediaFile video(String path, String thumbnail) => SharedMediaFile(
    path: path,
    thumbnail: thumbnail,
    type: SharedMediaType.video,
  );

  test('the copies of a transfer go when it is released', () async {
    final copy = file('$app/cache/shared_in/a/v.mp4');
    final thumb = file('$app/cache/shared_in/t/thumbnail.png');
    final other = file('${root.path}/elsewhere/v.mp4');
    await releaseShare([video(copy, thumb), video(other, other)]);
    expect(Directory('$app/cache/shared_in/a').existsSync(), isFalse);
    expect(Directory('$app/cache/shared_in/t').existsSync(), isFalse);
    expect(File(other).existsSync(), isTrue);
  });

  test('left-overs go when a share arrives and no other is unfinished', () async {
    addTearDown(() => shareClock = DateTime.now);
    final first = file('$app/cache/shared_in/first/v.mp4');
    final second = '$app/cache/shared_in/second/v.mp4';
    final left = file('$app/cache/shared_in/left/v.mp4');
    final a = [video(first, first)];
    final b = [video(second, second)];

    // just written: it may be the next transfer on its way
    await holdShare(a);
    expect(File(left).existsSync(), isTrue);
    await releaseShare(a);

    shareClock = () => DateTime.now().add(const Duration(hours: 1));
    file(first);
    await holdShare(a);
    expect(File(left).existsSync(), isFalse);
    expect(File(first).existsSync(), isTrue);

    final during = file('$app/cache/shared_in/during/v.mp4');
    file(second);
    await holdShare(b);
    expect(File(during).existsSync(), isTrue, reason: 'one is unfinished');
    await releaseShare(a);
    await releaseShare(b);
  });

  test('only an existing file by an absolute path is read', () async {
    await refused('file://${file('${root.path}/a')}');
    await refused('a');
    await refused('${root.path}/missing');
  });
}
