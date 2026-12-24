// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The core has one key-backup algorithm, so the page offers no other and
// shows no switch: one tap enables it.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/backup_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show BackupKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(BareChatBackend.resetBackend);

  testWidgets('one tap enables backup and the page has no switch', (
    tester,
  ) async {
    final mock = MockMatrixBackend();
    when(() => mock.enableBackup()).thenAnswer((_) async {});
    when(() => mock.backupState()).thenAnswer((_) async =>
        '{"enabled": false, "state": "Unknown", "exists_on_server": false}');
    BareChatBackend.injectTestBackend(mock);
    tester.view.physicalSize = const Size(800, 6000);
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

    expect(find.byType(SwitchListTile), findsNothing);

    await tester.tap(find.byKey(BackupKeys.backupEnable));
    await tester.pump();
    verify(() => mock.enableBackup()).called(1);
    await tester.pumpWidget(const SizedBox());
  });
}
