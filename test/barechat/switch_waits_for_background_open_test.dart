// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A switch to an account whose store is just being opened behind the app waits
// for that opening: two clients of one store at once leave it "locked", and the
// account looks signed out.
import 'dart:async';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/background_account_session.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/account_switch_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SwitchCore core;
  setUp(() async {
    core = SwitchCore(() => const []);
    await setUpSwitch(core);
    await addSwitchAccounts(core);
    await BareChatBackend().init();
  });
  tearDown(tearDownSwitch);

  test(
    'the switch opens the store after the background opening ended',
    () async {
      final opening = Completer<BackgroundAccountSession?>();
      final asked = <String>[];
      AccountManager.backgroundSessionStarter =
          ({required userId, required homeserver, required dbPath}) {
            asked.add(userId);
            return opening.future;
          };
      final behind = AccountManager().startBackgroundSyncForOtherAccounts();
      await pumpEventQueue();
      expect(asked, [switchBob]);

      final switched = AccountManager().switchTo(0);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        core.user,
        switchAlice,
        reason: "Bob's store is still being opened",
      );

      // Coming back to the app meanwhile does not open it a second time.
      await AccountManager().startBackgroundSyncForOtherAccounts();
      expect(asked, [switchBob]);

      opening.complete(null);
      await Future.wait([behind, switched]);
      expect(core.user, switchBob);
    },
  );
}
