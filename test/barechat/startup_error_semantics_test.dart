// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: the start-up error cause line is a plain text label in
// accessibility (a UIA Name), not a text field.
import 'dart:ui' show SemanticsFlag;

import 'package:barechat/barechat/startup_error_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> check(
    WidgetTester tester,
    StartupErrorApp app,
    String label,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    final finder = find.bySemanticsLabel(RegExp(label));
    expect(finder, findsOneWidget);
    final node = tester.getSemantics(finder);
    expect(node.hasFlag(SemanticsFlag.isTextField), isFalse);
    expect(node.hasFlag(SemanticsFlag.isReadOnly), isFalse);
    handle.dispose();
  }

  testWidgets('store-key cause is a plain label', (tester) async {
    await check(
      tester,
      StartupErrorApp(
        storeKeyUnavailable: true,
        storeKeyCause: 'CryptProtectData failed: 0x8009000B',
        onRetry: () {},
      ),
      'CryptProtectData failed',
    );
  });

  testWidgets('generic error detail is a plain label', (tester) async {
    await check(tester, StartupErrorApp(error: 'boom', onRetry: () {}), 'boom');
  });
}
