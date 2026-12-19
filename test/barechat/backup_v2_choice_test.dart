// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The v2 (hybrid) backup choice is found by its schema id, never by caption,
// and its incompatibility warning is visible once the choice is on.
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/backup_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show BackupIds, BackupKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;

  setUp(() => mock = MockMatrixBackend());
  tearDown(BareChatBackend.resetBackend);

  Future<void> pumpPage(WidgetTester tester) async {
    when(() => mock.backupState()).thenAnswer((_) async =>
        '{"enabled": false, "state": "Unknown", "exists_on_server": false}');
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
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('v2 choice found by id reveals the incompatibility warning', (
    tester,
  ) async {
    await pumpPage(tester);
    final handle = tester.ensureSemantics();

    final toggle = find.byKey(BackupKeys.backupHybridToggle);
    expect(toggle, findsOneWidget);
    expect(
      find.bySemanticsIdentifier(BackupIds.backupHybridToggle),
      findsOneWidget,
    );
    expect(find.byKey(BackupKeys.backupHybridWarning), findsNothing);

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    final warning = find.byKey(BackupKeys.backupHybridWarning);
    expect(warning, findsOneWidget);
    expect(
      find.bySemanticsIdentifier(BackupIds.backupHybridWarning),
      findsOneWidget,
    );
    expect(
      tester.widget<Text>(
        find.descendant(of: warning, matching: find.byType(Text)),
      ).data,
      contains('Element and older BareChat builds cannot read this backup'),
    );
    expect(find.byKey(BackupKeys.backupEnable), findsOneWidget);

    final dump = StringBuffer();
    final previous = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => dump.writeln(message);
    try {
      debugDumpSemanticsTree();
    } finally {
      debugPrint = previous;
    }
    const out = '/var/tmp/fleet/265-backup-v2-warning-dump.txt';
    File(out).writeAsStringSync(dump.toString());
    expect(
      dump.toString(),
      contains('Element and older BareChat builds cannot read this'),
    );
    handle.dispose();
  });

  testWidgets('enable passes v1 to the core when hybrid is off', (
    tester,
  ) async {
    await pumpPage(tester);

    await tester.tap(find.byKey(BackupKeys.backupEnable));
    await tester.pumpAndSettle();
    verify(() => mock.enableBackup('v1')).called(1);
    verifyNever(() => mock.enableBackup('v2'));
  });

  testWidgets('enable passes v2 to the core when hybrid is on', (
    tester,
  ) async {
    await pumpPage(tester);

    await tester.tap(find.byKey(BackupKeys.backupHybridToggle));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(BackupKeys.backupEnable));
    await tester.pumpAndSettle();
    verify(() => mock.enableBackup('v2')).called(1);
    verifyNever(() => mock.enableBackup('v1'));
  });
}
