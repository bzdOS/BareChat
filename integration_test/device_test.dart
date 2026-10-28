// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/l10n/l10n.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('REQ-AUTH-002: login screen renders', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCLogin(),
    ));
    await tester.pumpAndSettle(const Duration(seconds: 10));
    expect(find.byType(TextField), findsNWidgets(3));
  });

  testWidgets('REQ-AUTH-015: credentials can be entered', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCLogin(),
    ));
    await tester.pumpAndSettle(const Duration(seconds: 10));

    await tester.enterText(find.byType(TextField).at(0), 'http://10.0.2.2:8008');
    await tester.enterText(find.byType(TextField).at(1), 'alice');
    await tester.enterText(find.byType(TextField).at(2), 'password');
    await tester.pumpAndSettle();

    expect(find.textContaining('10.0.2.2'), findsWidgets);
  });
}