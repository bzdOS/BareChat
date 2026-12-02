// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// With the soft keyboard up on a narrow phone, the sign-in button must stay
// in the semantics tree, on screen and tappable without any scrolling. It sits
// outside the scrolling form, so a row added to the form cannot push it out.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // One test body for both locales: a second locale's first load does not
  // resolve in a second testWidgets zone of the same process.
  testWidgets('sign-in button reachable with keyboard up (ru, en)', (
    tester,
  ) async {
    for (final code in ['ru', 'en']) {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
      tester.view.physicalSize = const Size(400, 898);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 380);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      final handle = tester.ensureSemantics();
      final locale = Locale(code);
      // Warm-up: the first load of a locale per process races the first pump.
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const SizedBox(),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          // A larger system font, as many phones run: the form grows and
          // the button no longer fits under the fold by luck.
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.4)),
            child: child!,
          ),
          home: const BCLogin(),
        ),
      );
      // Deferred locale libraries load on real time, not fake-async time.
      for (var i = 0; i < 20 && find.byType(BCLogin).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      final label = L10n.of(tester.element(find.byType(BCLogin))).signIn;

      final button = find.byKey(LoginKeys.signIn);
      expect(button, findsOneWidget);
      expect(find.text(label), findsOneWidget);
      expect(find.bySemanticsLabel(label), findsWidgets);
      expect(button.hitTestable(), findsOneWidget);
      expect(
        tester.getBottomRight(button).dy,
        lessThanOrEqualTo(898 - 380),
        reason: 'the button sits under the keyboard',
      );
      // No scrolling happened; the button is just there.
      await tester.enterText(
        find.byKey(LoginKeys.username),
        'u',
      );
      await tester.enterText(
        find.byKey(LoginKeys.password),
        'p',
      );
      await tester.pump();
      expect(button.hitTestable(), findsOneWidget);
      handle.dispose();
    }
  });
}
