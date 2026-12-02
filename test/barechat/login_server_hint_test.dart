// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The empty login server field must not steer users to a public cloud server
// through its hint, and the resend paths must refuse an emptied server field
// without calling the backend.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final hsField = find.byKey(LoginKeys.homeserver);

  Future<void> pumpLogin(WidgetTester tester, {Locale? locale}) async {
    await AppSettings.init(loadWebConfigFile: false);
    tester.view.physicalSize = const Size(400, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Warm-up: the deferred l10n library for a locale loads in real async
    // time, which the fake-async test zone never advances on its own.
    await tester.runAsync(
      () => L10n.delegate.load(locale ?? const Locale('en')),
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const SizedBox(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
    // l10n uses deferred loading: a locale loaded for the first time in this
    // process needs extra frames before the screen builds.
    if (hsField.evaluate().isEmpty) {
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
    }
  }

  for (final code in ['en', 'ru']) {
    testWidgets('empty server field hint does not name matrix.org ($code)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await pumpLogin(tester, locale: Locale(code));
      final tf = tester.widget<TextField>(hsField);
      expect(tf.controller!.text, isEmpty);
      final hint = tf.decoration!.hintText;
      expect(hint, isNotNull);
      expect(hint!, isNotEmpty);
      expect(hint.toLowerCase(), isNot(contains('matrix.org')));
    });
  }

  testWidgets('resend email with an emptied server: error, no backend call', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final backend = MockMatrixBackend();
    when(
      () => backend.requestRegistrationTokenEmail(any(), any(), any()),
    ).thenAnswer((_) async => {'sid': 's1', 'client_secret': 'c1'});
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);

    await pumpLogin(tester);
    await tester.enterText(hsField, 'https://example.org');
    await tester.tap(find.text('No account? Register'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Email (optional)'),
      'a@example.org',
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Verify email'));
    await tester.tap(find.text('Verify email'));
    await tester.pumpAndSettle();
    verify(
      () => backend.requestRegistrationTokenEmail(any(), any(), any()),
    ).called(1);
    clearInteractions(backend);

    // The user empties the server field, then asks for a resend.
    await tester.enterText(hsField, '');
    await tester.pump();
    await tester.ensureVisible(find.text('Resend email'));
    await tester.tap(find.text('Resend email'));
    await tester.pumpAndSettle();

    expect(find.text('Enter homeserver URL and email'), findsOneWidget);
    verifyNever(
      () => backend.requestRegistrationTokenEmail(any(), any(), any()),
    );
  });
}
