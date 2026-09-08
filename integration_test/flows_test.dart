// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Wires the five existing, previously-UNWIRED flow files in
/// integration_test/flows/ into runnable `testWidgets` — they define
/// `Future<void> Function(WidgetTester)` flow functions
/// (basicMessaging/archiveChats/loginAndChatBackup/multiAccount) but no
/// file called them. `flutter test` only runs `test/` by default, and
/// nothing under `integration_test/` was ever passed to it either — these
/// were dead code before this pass, wired up here for the first time.
///
/// Run against the real sandbox homeserver (127.0.0.1:8449) with a real
/// `bc_`-prefixed account, via `flutter_test`'s own `flutter_tester` engine
/// (no VM Service, no Xvfb, no coordinates — same headless mechanism
/// scripts/ci.sh already documents for `flutter test`):
///
///   flutter test integration_test/flows_test.dart \
///     --dart-define=HOMESERVER=127.0.0.1:8449 \
///     --dart-define=USER1_NAME=bc_flowtest \
///     --dart-define=USER1_PW='BcFlowTest123!'
///
/// See this harness's report for what each flow ACTUALLY exercises today
/// (spoiler: four of the five are identical login+"a Scaffold rendered"
/// stubs, despite their names).
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'flows/auth_flows.dart';
import 'flows/basic_messaging.dart';
import 'flows/chat_flows.dart';
import 'flows/login_and_chat_backup.dart';
import 'flows/multi_account.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('auth_flows: login + finalLogout', (tester) async {
    await finalLogout(tester);
  });

  testWidgets('basic_messaging: login, app renders', (tester) async {
    await basicMessaging(tester);
  });

  testWidgets('chat_flows: archiveChats (login, app renders)', (tester) async {
    await archiveChats(tester);
  });

  testWidgets('login_and_chat_backup (login, app renders)', (tester) async {
    await loginAndChatBackup(tester);
  });

  testWidgets('multi_account (login, app renders)', (tester) async {
    await multiAccount(tester);
  });
}
