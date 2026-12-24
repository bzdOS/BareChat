// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The core has one key-backup algorithm, so the page offers no other and
// promises none: enabling asks for `v1` and nothing on it says "hybrid".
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

  testWidgets('enabling asks for v1 and the page does not say hybrid', (
    tester,
  ) async {
    final mock = MockMatrixBackend();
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

    final hybrid = RegExp('hybrid|quantum|\\bv2\\b', caseSensitive: false);
    expect(find.textContaining(hybrid), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);

    await tester.tap(find.byKey(BackupKeys.backupEnable));
    await tester.pumpAndSettle();
    expect(
      verify(() => mock.enableBackup(captureAny())).captured,
      ['v1'],
    );
    await tester.pumpWidget(const SizedBox());
  });
}
