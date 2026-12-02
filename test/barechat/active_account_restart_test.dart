// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('active_acct_');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void prefs(int active, String secondDb) {
    SharedPreferences.setMockInitialValues({
      'accounts': [
        '@a:x.org\u0001http://x.org\u0001${dir.path}/barechat.db',
        '@b:x.org\u0001http://x.org\u0001$secondDb',
      ],
      'active_account': active,
    });
  }

  test('restart with second account active opens its own db', () async {
    final second = '${dir.path}/barechat_new_123.db';
    Directory(second).createSync();
    prefs(1, second);
    expect(await resolveStartupDbPath(dir.path), second);
    AccountManager.resetForTest();
    await AccountManager().load();
    expect(AccountManager().activeIndex, 1);
    expect(AccountManager().accounts[1].dbPath, second);
  });

  test('first account active opens barechat.db', () async {
    final second = '${dir.path}/barechat_new_123.db';
    Directory(second).createSync();
    prefs(0, second);
    expect(await resolveStartupDbPath(dir.path), '${dir.path}/barechat.db');
  });

  test('no accounts persisted opens barechat.db', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await resolveStartupDbPath(dir.path), '${dir.path}/barechat.db');
  });

  test('missing active db falls back to barechat.db', () async {
    prefs(1, '${dir.path}/barechat_new_gone.db');
    expect(await resolveStartupDbPath(dir.path), '${dir.path}/barechat.db');
  });
}
