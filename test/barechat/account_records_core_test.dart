// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The records of an account on the real core, beside its real store: they open
// with the key of that store and without its SDK, and without that key nothing
// is read, written or changed.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_records.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('bc-account-records');
  });
  tearDown(() async {
    BareChatBackend.resetBackend();
    await RustSdkBackend.storeClosed(dir.path);
    await dir.delete(recursive: true);
  });

  test('open with the key of the store and with nothing else', () async {
    await BareChatBackend().init(dbPath: dir.path);
    final records = AccountRecords.core(dir.path);
    await records.apply([RecordOp.put('scheduled', '1', 'private words')]);
    expect(await records.list('scheduled'), {'1': 'private words'});

    final file = File('${dir.path}/local.sqlite3');
    final held = file.readAsBytesSync();
    expect(latin1.decode(held).contains('private words'), isFalse);

    FlutterSecureStorage.setMockInitialValues({});
    final locked = AccountRecords.core(dir.path);
    await expectLater(
      locked.list('scheduled'),
      throwsA(
        isA<RecordsUnavailableException>().having(
          (e) => e.reason,
          'reason',
          'no_key',
        ),
      ),
    );
    await expectLater(
      locked.apply([RecordOp.put('scheduled', '2', 'x')]),
      throwsA(isA<RecordsUnavailableException>()),
    );
    expect(file.readAsBytesSync(), held);
  });

  test('are not made where there is no store', () async {
    await expectLater(
      AccountRecords.core(
        dir.path,
      ).apply([RecordOp.put('scheduled', '1', 'x')]),
      throwsA(isA<RecordsUnavailableException>()),
    );
    expect(dir.listSync(), isEmpty);
  });
}
