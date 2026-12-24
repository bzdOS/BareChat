// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A store that could not be opened behind the app (a locked device keeps the
// key) is tried again on return, one opening at a time.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/background_account_session.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a background session not opened is asked for again on return',
    () async {
      SharedPreferences.setMockInitialValues({
        'accounts': ['@b:x\u0001http://x\u0001/nowhere/b.db'],
        'active_account': 0,
      });
      AccountManager.resetForTest();
      await AccountManager().load(docsDir: '/nowhere');
      final asked = <String>[];
      final answer = Completer<BackgroundAccountSession?>();
      final real = AccountManager.backgroundSessionStarter;
      addTearDown(() => AccountManager.backgroundSessionStarter = real);
      AccountManager.backgroundSessionStarter =
          ({required userId, required homeserver, required dbPath}) {
            asked.add(userId);
            return asked.length == 1 ? answer.future : Future.value();
          };
      final first = AccountManager().startBackgroundSyncForOtherAccounts();
      await AccountManager().startBackgroundSyncForOtherAccounts();
      expect(asked, ['@b:x'], reason: 'the same store opened twice at once');
      answer.complete(null);
      await first;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        binding.handleAppLifecycleStateChanged(state);
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(asked, ['@b:x', '@b:x']);
    },
  );
}
