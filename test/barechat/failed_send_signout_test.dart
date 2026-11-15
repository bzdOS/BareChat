// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Removing an account (sign-out) must drop the unsent message text saved for
// it; text that failed to send must not outlive the account on disk.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/failed_send_store.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('removeAccount clears that account\'s saved failed sends', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    BareChatBackend.enableTestMode();
    final mock = MockMatrixBackend();
    when(() => mock.wipeStore(any())).thenAnswer((_) async {});
    when(mock.getOwnAvatarUrl).thenAnswer((_) async => '');
    when(mock.getOwnDisplayName).thenAnswer((_) async => 'Alice');
    when(mock.listCustomProfileFields)
        .thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
    mock.fakeLogin('alice', 'https://example.org');
    final mgr = AccountManager();
    addTearDown(() {
      BareChatBackend.resetBackend();
      BareChatBackend.disableTestMode();
      mgr.disposeBackgroundSessionsForTest();
    });
    await mgr.load();
    await mgr.addAccount(userId: 'bob', homeserver: 'https://example.org');
    await mgr.addAccount(userId: 'alice', homeserver: 'https://example.org');
    await Future.delayed(Duration.zero);

    const f = FailedSend(id: 't', body: 'unsent', messageType: 'm.text', createdAtMs: 1);
    await FailedSendStore.add('bob', '!r:s', f);
    await FailedSendStore.add('alice', '!r:s', f);

    final idx = mgr.accounts.indexWhere((a) => a.userId == 'bob');
    await mgr.removeAccount(idx);

    expect(await FailedSendStore.load('bob', '!r:s'), isEmpty);
    expect(await FailedSendStore.load('alice', '!r:s'), hasLength(1));
  });
}
