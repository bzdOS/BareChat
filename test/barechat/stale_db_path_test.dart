// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/account_record.dart';
import 'package:barechat/barechat/app/push_usecase.dart' show resolveBackgroundDbPath;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The account list records absolute store paths. After the home directory was
// moved the recorded path is stale; the store must be found under the current
// data directory instead of silently opening a fresh empty one.
void main() {
  late Directory dir;
  const stale = '/var/tmp/barechat-coder/no-such-old-home/app';
  setUp(() => dir = Directory.systemTemp.createTempSync('stale_db_'));
  tearDown(() => dir.deleteSync(recursive: true));

  void prefs(String secondDb) => SharedPreferences.setMockInitialValues({
        'accounts': [
          '@a:x.org\u0001http://x.org\u0001$stale/barechat.db',
          '@b:x.org\u0001http://x.org\u0001$secondDb',
        ],
        'active_account': 1,
      });

  test('rebaseDbPath: existing path kept, stale path mapped to the data dir', () {
    Directory('${dir.path}/barechat_new_5.db').createSync();
    expect(rebaseDbPath('$stale/barechat_new_5.db', dir.path), '${dir.path}/barechat_new_5.db');
    expect(rebaseDbPath('${dir.path}/barechat_new_5.db', dir.path), '${dir.path}/barechat_new_5.db');
    expect(rebaseDbPath('$stale/barechat_new_6.db', dir.path), '$stale/barechat_new_6.db');
  });

  test('startup opens the moved store of the active account, not barechat.db', () async {
    Directory('${dir.path}/barechat_new_5.db').createSync();
    prefs('$stale/barechat_new_5.db');
    expect(await resolveStartupDbPath(dir.path), '${dir.path}/barechat_new_5.db');
    expect(await resolveBackgroundDbPath(dir.path), '${dir.path}/barechat_new_5.db');
  });

  test('AccountManager.load maps recorded paths onto the current data dir', () async {
    Directory('${dir.path}/barechat_new_5.db').createSync();
    prefs('$stale/barechat_new_5.db');
    AccountManager.resetForTest();
    await AccountManager().load(docsDir: dir.path);
    expect(AccountManager().accounts[1].dbPath, '${dir.path}/barechat_new_5.db');
    expect(AccountManager().accounts[0].dbPath, '$stale/barechat.db');
  });
}
