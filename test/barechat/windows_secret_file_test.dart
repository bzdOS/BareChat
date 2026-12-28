// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The secrets of the app on Windows lie in one file; see
// third_party/flutter_secure_storage_windows/PATCH.md. DPAPI is replaced by a
// cipher of this test, the file handling is the one that ships.
import 'dart:io';
import 'dart:typed_data';

import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
// ignore: implementation_imports
import 'package:flutter_secure_storage_windows/src/flutter_secure_storage_windows_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

/// The storage of the versions before 2.0, with nothing in it.
class _NothingOlder extends FlutterSecureStoragePlatform {
  @override
  dynamic noSuchMethod(Invocation i) => switch (i.memberName) {
    #read => Future<String?>.value(),
    #readAll => Future.value(<String, String>{}),
    #containsKey => Future.value(false),
    _ => Future<void>.value(),
  };
}

void main() {
  late Directory dir;
  late File file;
  var locked = false;

  Uint8List flip(Uint8List b) =>
      Uint8List.fromList([for (final x in b) x ^ 0x5a]);

  /// The plugin as a new start of the application makes it.
  void start() =>
      FlutterSecureStoragePlatform.instance = createFlutterSecureStorageWindows(
        _NothingOlder(),
        DpapiJsonFileMapStorage(
          filePath: () async => file.path,
          protect: flip,
          unprotect: (b) =>
              locked ? throw const FormatException('locked') : flip(b),
        ),
      );

  const storage = FlutterSecureStorage();

  setUp(() {
    dir = Directory.systemTemp.createTempSync('bc_secret_file');
    file = File('${dir.path}/deep/flutter_secure_storage.dat');
    locked = false;
    start();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test(
    'keys made at the same moment are all there at the next start',
    () async {
      final stores = [for (var i = 0; i < 8; i++) '/data/store$i'];
      final keys = StoreKeyService(randomB64: (n) => '${'A' * 43}=');
      await Future.wait(stores.map(keys.obtain));
      start();
      for (final s in stores) {
        expect(await StoreKeyService().existing(s), isNotNull, reason: s);
      }
    },
  );

  test('a deletion beside a write takes nothing else with it', () async {
    await storage.write(key: 'old', value: '1');
    await Future.wait([
      storage.delete(key: 'old'),
      storage.write(key: 'new', value: '2'),
      storage.write(key: 'newer', value: '3'),
    ]);
    expect(await storage.readAll(), {'new': '2', 'newer': '3'});
  });

  test('a call that fails does not stop the next one', () async {
    await storage.write(key: 'a', value: '1');
    locked = true;
    final failed = storage.read(key: 'a');
    final next = storage.containsKey(key: 'b');
    await expectLater(failed, throwsFormatException);
    expect(await next, isFalse);
  });

  test('a write cut short leaves the old file in force', () async {
    await storage.write(key: 'a', value: '1');
    final whole = file.readAsBytesSync();
    // What a stop in the middle of the next write leaves behind.
    File('${file.path}.new').writeAsBytesSync(whole.sublist(0, 3));
    start();
    expect(await storage.read(key: 'a'), '1');
    await storage.write(key: 'b', value: '2');
    expect(await storage.readAll(), {'a': '1', 'b': '2'});
    expect(File('${file.path}.new').existsSync(), isFalse);
  });

  test('a file is replaced, never written in place', () async {
    await storage.write(key: 'a', value: '1');
    final open = file.openSync();
    addTearDown(open.closeSync);
    final before = open.lengthSync();
    await storage.write(key: 'b', value: '2' * 100);
    expect(open.lengthSync(), before);
  });

  test('a file that cannot be decrypted is kept and comes back', () async {
    await storage.write(key: 'a', value: '1');
    await storage.write(key: 'b', value: '1');
    locked = true;
    await expectLater(storage.read(key: 'a'), throwsFormatException);
    // Still locked: the application goes on with an empty file.
    expect(await storage.read(key: 'a'), isNull);
    locked = false;
    await storage.write(key: 'b', value: '2');
    start();
    expect(await storage.readAll(), {'a': '1', 'b': '2'});
    expect(dir.listSync(recursive: true).whereType<File>(), hasLength(1));
  });

  test('a file that cannot be read is an error, not an empty one', () async {
    await storage.write(key: 'a', value: '1');
    final aside = file.renameSync('${file.path}.held');
    // A directory in its place: it is there and cannot be read.
    Directory(file.path).createSync();
    await expectLater(
      storage.read(key: 'a'),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      storage.write(key: 'b', value: '2'),
      throwsA(isA<FileSystemException>()),
    );
    Directory(file.path).deleteSync();
    aside.renameSync(file.path);
    expect(await storage.readAll(), {'a': '1'});
  });

  test('a key the storage did not keep is not handed out', () async {
    FlutterSecureStoragePlatform.instance = _NothingOlder();
    await expectLater(
      StoreKeyService(randomB64: (n) => '${'A' * 43}=').obtain('/data/s'),
      throwsA(isA<StoreKeyUnavailableException>()),
    );
  });
}
