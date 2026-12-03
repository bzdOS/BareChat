// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Adding an account while the saved one sits on an unreachable address used
// to hold the splash for 30 s: the displaced account's store was opened on
// the login path. Behaviour test: the old client's start is replaced by one
// that never finishes; addAccount must still return at once, must not open
// the old client before the new account's first sync, and the new account
// must be registered and active.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/background_account_session.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

class _FakeDocs extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _FakeDocs(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'add account does not wait for an old account that never opens',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
        <String, String>{},
      );
      AccountManager.resetDocsDirCacheForTest();
      AccountManager.resetForTest();
      final docs = await Directory.systemTemp.createTemp('barechat_add_dead_');
      addTearDown(() async {
        AccountManager.backgroundSessionStarter =
            BackgroundAccountSession.start;
        if (await docs.exists()) await docs.delete(recursive: true);
      });
      PathProviderPlatform.instance = _FakeDocs(docs.path);

      BareChatBackend.enableTestMode();
      final mock = MockMatrixBackend();
      BareChatBackend.injectTestBackend(mock);
      addTearDown(() {
        BareChatBackend.resetBackend();
        BareChatBackend.disableTestMode();
      });
      await BareChatBackend().init(dbPath: '${docs.path}/barechat.db');
      mock.fakeLogin('old', 'localhost');
      final oldId = BareChatBackend().userId!;
      await AccountManager().addAccount(
        userId: oldId,
        homeserver: 'http://192.0.2.1:18080',
      );

      final started = <String>[];
      final hung = Completer<BackgroundAccountSession?>();
      AccountManager.backgroundSessionStarter =
          ({required userId, required homeserver, required dbPath}) {
            started.add(userId);
            return hung.future;
          };

      // The singleton is on the old account for the hand-off bookkeeping.
      await AccountManager().beginAddAccount();
      mock.fakeLogin('new', 'localhost');
      final newId = BareChatBackend().userId!;
      var returned = false;
      final add = AccountManager()
          .addAccount(userId: newId, homeserver: 'http://127.0.0.1:8008')
          .then((_) => returned = true);
      await add.timeout(const Duration(seconds: 5));
      expect(returned, isTrue);
      expect(AccountManager().accounts.map((a) => a.userId), [oldId, newId]);
      expect(AccountManager().activeIndex, 1);

      // Give the unawaited hand-off every chance to run: it must still be
      // waiting for the new account's first sync, not opening the old store.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        started,
        isEmpty,
        reason: 'the old account must not be opened before the new one synced',
      );
    },
  );
}
