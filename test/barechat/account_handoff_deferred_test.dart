// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/background_account_session.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late List<String> started;
  late Completer<void> firstSync;
  late String uid;
  var n = 0;
  final origStarter = AccountManager.backgroundSessionStarter;
  final origWaiter = AccountManager.firstSyncWaiter;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init(dbPath: null);
    uid = '@deferred-${n++}:localhost';
    await AccountManager().addAccount(
      userId: uid,
      homeserver: 'https://localhost',
    );
    started = [];
    firstSync = Completer<void>();
    AccountManager.firstSyncWaiter = () => firstSync.future;
    AccountManager.backgroundSessionStarter =
        ({required userId, required homeserver, required dbPath}) async {
          started.add(userId);
          return null as BackgroundAccountSession?;
        };
  });

  tearDown(() {
    AccountManager.backgroundSessionStarter = origStarter;
    AccountManager.firstSyncWaiter = origWaiter;
  });

  test('background start waits for the new account first sync', () async {
    final f = AccountManager().startBackgroundSessionAfterFirstSync(uid);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(started, isEmpty, reason: 'must not start before first sync');
    firstSync.complete();
    await f;
    expect(started, [uid]);
  });

  testWidgets(
    'background start happens at 20 s if first sync never completes',
    (tester) async {
      AccountManager().startBackgroundSessionAfterFirstSync(uid);
      await tester.pump(const Duration(seconds: 19, milliseconds: 900));
      expect(started, isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
      expect(started, [uid]);
    },
  );
}
