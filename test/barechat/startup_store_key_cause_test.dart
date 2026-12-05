// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: the store-key start-up screen names the underlying cause.
import 'dart:async';

import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/startup.dart';
import 'package:barechat/barechat/startup_error_app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('store-key screen shows the given cause', (tester) async {
    await tester.pumpWidget(StartupErrorApp(onRetry: () {}, storeKeyUnavailable: true, storeKeyCause: 'PlatformException: x: CryptProtectData failed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('CryptProtectData failed'), findsOneWidget);
    expect(find.textContaining('could not get its encryption key'), findsOneWidget);
  });

  testWidgets('timeout cause is shown', (tester) async {
    await tester.pumpWidget(StartupErrorApp(onRetry: () {}, storeKeyUnavailable: true, storeKeyCause: 'timed out after 60s'));
    await tester.pumpAndSettle();
    expect(find.textContaining('timed out after 60s'), findsOneWidget);
  });

  testWidgets('non-store-key error detail still shows', (tester) async {
    await tester.pumpWidget(StartupErrorApp(onRetry: () {}, error: 'boom-detail'));
    await tester.pumpAndSettle();
    expect(find.textContaining('boom-detail'), findsOneWidget);
  });

  testWidgets('startupErrorFor maps a PlatformException cause to the screen', (tester) async {
    final w = startupErrorFor(
      StoreKeyUnavailableException(PlatformException(code: 'x', message: 'CryptProtectData failed'), timedOut: false),
      () {},
    );
    await tester.pumpWidget(w);
    await tester.pumpAndSettle();
    expect(find.textContaining('CryptProtectData failed'), findsOneWidget);
  });

  testWidgets('startupErrorFor maps a timeout to the timeout text', (tester) async {
    final w = startupErrorFor(
      StoreKeyUnavailableException(TimeoutException('t', const Duration(seconds: 60)), timedOut: true),
      () {},
    );
    await tester.pumpWidget(w);
    await tester.pumpAndSettle();
    expect(find.textContaining('timed out after 60s'), findsOneWidget);
  });

  test('cause text is single-line and capped at 300', () {
    final t = storeKeyCauseText(StoreKeyUnavailableException(Exception('a\n  b ${'z' * 500}'), timedOut: false));
    expect(t.contains('\n'), false);
    expect(t.length, 300);
    expect(t.startsWith('_Exception: Exception: a b'), true);
  });
}
