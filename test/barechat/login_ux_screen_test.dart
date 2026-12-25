// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Login screen: one state of the server check at a time, a visible
// plaintext warning beside the address field, a single title, and
// consistently aligned secondary actions.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpLogin(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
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
  }

  final server = find.byKey(LoginKeys.homeserver);

  testWidgets('20: a failed check never shows a confirmed server', (
    tester,
  ) async {
    await pumpLogin(tester);
    await tester.enterText(server, 'https://nowhere.invalid');
    await tester.enterText(
      find.byKey(LoginKeys.username),
      'u',
    );
    await tester.enterText(
      find.byKey(LoginKeys.password),
      'p',
    );
    final state = tester.state<BCLoginController>(find.byType(BCLogin));
    // Simulate the stale "confirmed" left from an earlier success, then
    // run the check again; it fails (no backend in the test).
    state.debugSetResolved('https://old.example');
    await tester.pump();
    expect(find.textContaining('Verified:'), findsOneWidget);
    await tester.tap(find.byType(FilledButton).first);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    final hasError = findGlyph(BCIcons.alert).evaluate().isNotEmpty;
    final hasConfirmed = find.textContaining('Verified:').evaluate().isNotEmpty;
    expect(hasError && hasConfirmed, isFalse);
    expect(hasError, isTrue);
    expect(hasConfirmed, isFalse);
  });

  testWidgets(
    '21: plaintext warning sits under the address field, in error colour with an icon',
    (tester) async {
      await pumpLogin(tester);
      await tester.enterText(server, 'http://example.test');
      await tester.pumpAndSettle();
      final warning = find.byKey(LoginKeys.connectionWarning);
      expect(warning, findsOneWidget);
      expect(
        find.descendant(
          of: warning,
          matching: findGlyph(BCIcons.warn),
        ),
        findsOneWidget,
      );
      final text = tester.widget<Text>(
        find.descendant(of: warning, matching: find.byType(Text)),
      );
      final scheme = Theme.of(tester.element(warning)).colorScheme;
      expect(text.style?.color, scheme.error);
      final field = tester.getRect(server);
      final w = tester.getRect(warning);
      expect(w.top, greaterThanOrEqualTo(field.bottom));
      expect(w.top - field.bottom, lessThan(40));
      expect(w.left, lessThan(field.left + 40));
    },
  );

  testWidgets('22: one title, secondary actions share an alignment', (
    tester,
  ) async {
    await pumpLogin(tester);
    expect(find.text(L10nEn().loginSignInToBareChat), findsNothing);
    expect(find.text(L10nEn().appNameWordmark), findsNothing);
    expect(find.text(L10nEn().loginAppBarTitle), findsOneWidget);
    final forgot = tester.getRect(
      find
          .ancestor(
            of: find.text(L10nEn().loginForgotPasswordTitle),
            matching: find.byType(TextButton),
          )
          .first,
    );
    final reg = tester.getRect(
      find
          .ancestor(
            of: find.text(L10nEn().loginNoAccountRegister),
            matching: find.byType(TextButton),
          )
          .first,
    );
    expect((forgot.left - reg.left).abs(), lessThanOrEqualTo(2));
  });
}
