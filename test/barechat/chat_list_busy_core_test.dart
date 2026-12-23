// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A core that answers "busy" (a sync worker holds its model) neither blanks the
// chat list nor leaves it on the fallback: the rooms stay on screen and the
// core is asked again, without any backend notification, until it answers.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/account_switch_fixtures.dart';
import 'support/finders.g.dart';

/// The one room row on screen is Alice's: found by its schema identifier, named by what it says.
void expectAliceRow(WidgetTester tester) {
  expect(ChatlistFinders.roomRow, findsOneWidget);
  expect(
    tester.getSemantics(ChatlistFinders.roomRow).label,
    contains('Alice room'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SwitchCore core;

  setUp(() async {
    core = SwitchCore(() => const []);
    await setUpSwitch(core);
  });
  tearDown(tearDownSwitch);

  testWidgets('a busy core: the rooms stay and the core is asked again', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await addSwitchAccounts(core);
      await BareChatBackend().init();
      await BareChatBackend().startSync();
    });
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatList(),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expectAliceRow(tester);

    // A new search is a new config: the core has no cached answer for it.
    core.busyAnswers = 3;
    final before = core.stateCalls;
    await tester.enterText(ChatlistFinders.searchField, 'Alice');
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      expectAliceRow(tester);
    }
    expect(core.busyAnswers, 0, reason: 'asked again until it answered');
    expect(core.stateCalls, before + 4);

    await tester.pump(const Duration(seconds: 2));
    expect(core.stateCalls, before + 4, reason: 'answered: no more asking');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
