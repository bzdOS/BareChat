// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Two defects from one report: with a saved account on an unreachable
// address, (1) adding another account sat on the splash for 30 s, and (2) a
// re-login of the same user at a different homeserver address left the old
// address in the saved record, so the app kept dialling the dead one.
import 'dart:io';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/account_record.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDocs extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _FakeDocs(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AccountManager.resetDocsDirCacheForTest();
    AccountManager.resetForTest();
    FlutterSecureStoragePlatform.instance =
        TestFlutterSecureStoragePlatform(<String, String>{});
  });

  testWidgets('load() with a first account on a dead address takes no fake time',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kAccountRecordsPrefKey: [
        encodeAccountRecord(
          userId: '@dead:localhost',
          homeserver: 'http://192.0.2.1:18080',
          dbPath: '/nonexistent/barechat.db',
        ),
        encodeAccountRecord(
          userId: '@live:localhost',
          homeserver: 'http://127.0.0.1:8008',
          dbPath: '/nonexistent/barechat_new_1.db',
        ),
      ],
    });
    var done = false;
    AccountManager().load().then((_) => done = true);
    await tester.pump(const Duration(seconds: 1));
    expect(done, isTrue,
        reason: 'load() is a local read; it must not wait on any server');
    expect(AccountManager().accounts, hasLength(2));
  });

  test('re-login of the same user at a new homeserver updates the saved address',
      () async {
    SharedPreferences.setMockInitialValues({});
    final docs = await Directory.systemTemp.createTemp('barechat_hs_update_');
    addTearDown(() async {
      if (await docs.exists()) await docs.delete(recursive: true);
    });
    PathProviderPlatform.instance = _FakeDocs(docs.path);

    await BareChatBackend().init(dbPath: '${docs.path}/barechat.db');
    await AccountManager().addAccount(
      userId: '@tester1:localhost',
      homeserver: 'http://192.0.2.1:18080',
    );
    await BareChatBackend().init(dbPath: '${docs.path}/barechat_new_9.db');
    await AccountManager().addAccount(
      userId: '@tester1:localhost',
      homeserver: 'http://127.0.0.1:8008',
    );

    final a = AccountManager().accounts.single;
    expect(a.homeserver, 'http://127.0.0.1:8008');
    expect(a.dbPath, '${docs.path}/barechat_new_9.db',
        reason: 'the account follows the store holding the new session');
    final saved = (await SharedPreferences.getInstance())
        .getStringList(kAccountRecordsPrefKey)!;
    expect(saved.single, contains('127.0.0.1:8008'));
    expect(saved.single, isNot(contains('192.0.2.1')));
  });
}
