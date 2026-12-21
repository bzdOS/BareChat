// GENERATED — do not edit, run python3 scripts/gen_schema.py
//
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../mocks/mock_matrix_backend.dart';
import '../support/finders.g.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockMatrixBackend mock;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    mock = MockMatrixBackend();
    when(() => mock.discoverHomeserver(any()))
        .thenAnswer((_) async => 'https://example.org');
    when(() => mock.login(any(), any(), any())).thenAnswer(
        (_) async => throw Exception('403 Forbidden: M_FORBIDDEN wrong password'));
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  testWidgets('scenario login', (tester) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
    // step enter-homeserver
    await tester.enterText(LoginFinders.homeserver, 'https://example.org');
    await tester.pump();
    // step enter-username
    await tester.enterText(LoginFinders.username, 'alice');
    await tester.pump();
    // step enter-password
    await tester.enterText(LoginFinders.password, 'wrong');
    await tester.pump();
    // step tap-sign-in
    await tester.tap(LoginFinders.signIn);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    // step expect-wrong-password
    expect(find.descendant(of: LoginFinders.error, matching: find.text(L10nEn().loginErrorWrongPassword)), findsOneWidget);
    // step expect-forgot-password
    expect(LoginFinders.forgotPassword, findsOneWidget);
    // step expect-logo
    expect(LoginFinders.logo, findsOneWidget);
    // step expect-sign-in-focus-ring
    expect(LoginFinders.signInFocusRing, findsOneWidget);
    // step expect-connection-note
    expect(LoginFinders.connectionNote, findsOneWidget);
    handle.dispose();
  });
}
