// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Tab order on the login form: password -> Sign in.
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
  });

  testWidgets('Tab from password lands on Sign in', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCLogin(),
    ));
    await tester.pumpAndSettle();

    // Focus the password field.
    await tester.tap(find.byKey(const ValueKey('login_password_field')));
    await tester.pump();
    final pwField = tester.widget<TextField>(find.byKey(const ValueKey('login_password_field')));
    expect(pwField.focusNode!.hasFocus, isTrue);

    // Tab once.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    final signInBtn = tester.widget<FilledButton>(find.byKey(const ValueKey('login_sign_in_button')));
    expect(signInBtn.focusNode!.hasFocus, isTrue, reason: 'Tab from password should land on Sign in');
  });
}