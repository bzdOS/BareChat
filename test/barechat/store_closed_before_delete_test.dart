// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: A store is deleted only after it is closed: while a call is still
// inside the core on a disposed backend, both RustSdkBackend.storeClosed and
// wipeStore wait for it, and the wipe happens off the calling isolate.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('barechat_close_'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('a wipe waits for the call still inside the disposed backend', () async {
    final b = RustSdkBackend();
    if (!b.isAvailable) {
      markTestSkipped('native core not available');
      return;
    }
    final path = '${tmp.path}/barechat.db';
    await b.init(dbPath: path, storeKey: const StoreKey.unencrypted());
    File('$path/kept').createSync(recursive: true);

    final inCore = Completer<void>();
    final call = b.guardedReadForTest(() => inCore.future);
    b.dispose();

    var closed = false;
    var wiped = false;
    final waiting = RustSdkBackend.storeClosed(path).then((_) => closed = true);
    final wipe = b.wipeStore(path).then((_) => wiped = true);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(closed, isFalse);
    expect(wiped, isFalse);
    expect(Directory(path).existsSync(), isTrue);

    inCore.complete();
    await Future.wait([call, waiting, wipe]);
    expect(Directory(path).existsSync(), isFalse);
  });
}
