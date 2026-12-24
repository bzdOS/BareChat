// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A screen's handle belongs to the account it was taken under. Whatever the
// screen does after that account was left - after a file picker, a dialog, a
// timer - fails instead of running as the account opened next.

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';

import '../mocks/mock_matrix_backend.dart';

class _Sent extends MockMatrixBackend {
  final sent = <String>[];

  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {}
  @override
  Future<void> leaveRoom(String roomId) async => sent.add(roomId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    BareChatBackend.disableTestMode();
    BareChatBackend.resetBackend();
  });

  test('a handle taken before a switch does not act after it', () async {
    final mock = _Sent();
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(mock);
    Future<void> open() =>
        BareChatBackend().init().then((_) {}, onError: (Object _) {});
    await open();

    final before = BareChatBackend.screen();
    await before.leaveRoom('!mine');
    await open();

    await expectLater(
      before.leaveRoom('!late'),
      throwsA(isA<SessionClosedError>()),
    );
    expect(
      () => before.backend,
      throwsA(isA<SessionClosedError>()),
      reason: 'the core is not handed out either',
    );
    await BareChatBackend.screen().leaveRoom('!theirs');
    expect(mock.sent, ['!mine', '!theirs']);
  });
}
