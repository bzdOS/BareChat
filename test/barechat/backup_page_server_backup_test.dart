// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// BCBackupPage on a device that lacks the key of a backup that exists on the
// server: it must not read as "backup is off" and must not offer "Enable".
// The same holds while the state is not known.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/backup_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../mocks/mock_matrix_backend.dart';
import 'support/finders.g.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;

  Future<void> pumpPage(WidgetTester tester, String stateJson) async {
    when(() => mock.backupState()).thenAnswer((_) async => stateJson);
    BareChatBackend.injectTestBackend(mock);
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCBackupPage(),
      ),
    );
    await tester.pumpAndSettle();
    // Stop the page's periodic refresh timer before the test ends.
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
    });
  }

  setUp(() => mock = MockMatrixBackend());
  tearDown(BareChatBackend.resetBackend);

  testWidgets('backup on the server, not active here: own state, no Enable', (
    tester,
  ) async {
    await pumpPage(
      tester,
      '{"enabled": false, "state": "Unknown", "exists_on_server": true}',
    );

    expect(find.textContaining('A backup exists on your server'), findsWidgets);
    expect(find.text('Backup is OFF'), findsNothing);
    expect(find.textContaining('Unknown'), findsNothing);
    expect(find.text('Enable backup'), findsNothing);
    expect(find.text('Restore on this device'), findsOneWidget);
    expect(find.text('Recovery key'), findsWidgets); // restore card field
  });

  testWidgets('no backup on the server: still OFF with an Enable button', (
    tester,
  ) async {
    await pumpPage(
      tester,
      '{"enabled": false, "state": "Unknown", "exists_on_server": false}',
    );

    expect(find.text('Backup is OFF'), findsOneWidget);
    expect(find.text('Enable backup'), findsOneWidget);
    expect(find.textContaining('A backup exists on your server'), findsNothing);
    expect(find.text('Restore on this device'), findsOneWidget);
  });

  late L10n en;
  setUpAll(() async => en = await L10n.delegate.load(const Locale('en')));

  String textOf(WidgetTester tester, Finder finder) =>
      tester.widget<Text>(finder).data!;

  /// Every state line on screen, whichever of them are shown, avoids "off".
  void expectNeverOff(WidgetTester tester) {
    final off = {
      BackupFinders.stateTitleByKey: en.backupIsOffLabel,
      BackupFinders.stateNoteByKey: en.backupStateLabel(en.stateOff),
      BackupFinders.stateValueByKey: en.backupStateValueLabel(en.stateOff),
    };
    off.forEach((finder, text) {
      if (finder.evaluate().isNotEmpty) {
        expect(textOf(tester, finder), isNot(text));
      }
    });
    expect(BackupFinders.stateChipByKey, findsNothing);
  }

  testWidgets('status not answered yet: no "off" anywhere', (tester) async {
    final answer = Completer<String>();
    when(() => mock.backupState()).thenAnswer((_) => answer.future);
    BareChatBackend.injectTestBackend(mock);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCBackupPage(),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expectNeverOff(tester);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('status failed: says it could not check, not "off"', (
    tester,
  ) async {
    await pumpPage(tester, '{"error": "not logged in"}');
    expectNeverOff(tester);
    expect(
      textOf(tester, BackupFinders.stateValueByKey),
      en.backupStateValueLabel(en.stateCheckFailed),
    );
  });

  for (final state in ['Creating', 'Enabling', 'Resuming', 'Downloading']) {
    testWidgets('core state $state reads as checking, not "off"', (
      tester,
    ) async {
      await pumpPage(
        tester,
        '{"enabled": false, "state": "$state", "exists_on_server": false}',
      );
      expectNeverOff(tester);
      expect(
        textOf(tester, BackupFinders.stateValueByKey),
        en.backupStateValueLabel(en.stateChecking),
      );
      expect(BackupFinders.backupEnableByKey, findsNothing);
    });
  }
}
