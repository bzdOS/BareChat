// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Regression lock for the credential fields on a short viewport.
//
// Found on a 1280x800 device at 240dpi: the layout surface is 853x533 logical,
// which is less height than the form asks for. The platform tree then exposes
// a single EditText - the homeserver field - and the username and password
// fields sit below the fold, so reaching them means scrolling and the
// accessibility tree flags them as hidden.
//
// The existing debt test pumps the screen at 1280x800 with a device pixel ratio
// of 1.0, so it lays out against 1280x800 logical and never sees this. These
// tests pump the geometry the device actually reports, which is the only place
// the defect is visible.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // What the device reports: 1280x800 physical at 240dpi is 853x533 logical.
  const physical = Size(1280, 800);
  const ratio = 1.5;

  Future<void> pumpLogin(
    WidgetTester tester, {
    Size size = physical,
    double pixelRatio = ratio,
  }) async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = pixelRatio;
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

  // The height the body gets once the app bar has taken its share. A field
  // inside it is on the first screenful, with no scrolling involved.
  double bodyHeight(WidgetTester tester, [Size size = physical, double r = ratio]) =>
      size.height / r - kToolbarHeight;

  testWidgets('username field is on the first screenful at 853x533', (
    tester,
  ) async {
    await pumpLogin(tester);
    final field = find.byKey(const ValueKey('login_username_field'));
    expect(field, findsOneWidget);
    expect(
      tester.getBottomRight(field).dy,
      lessThanOrEqualTo(bodyHeight(tester)),
      reason: 'the username field needs a scroll to reach on this viewport',
    );
  });

  testWidgets('password field is on the first screenful at 853x533', (
    tester,
  ) async {
    await pumpLogin(tester);
    final field = find.byKey(const ValueKey('login_password_field'));
    expect(field, findsOneWidget);
    expect(
      tester.getBottomRight(field).dy,
      lessThanOrEqualTo(bodyHeight(tester)),
      reason: 'the password field needs a scroll to reach on this viewport',
    );
  });

  testWidgets('a 400x800 phone keeps the single column and both fields', (
    tester,
  ) async {
    await pumpLogin(tester, size: const Size(400, 800), pixelRatio: 1.0);
    final username = find.byKey(const ValueKey('login_username_field'));
    final password = find.byKey(const ValueKey('login_password_field'));
    for (final field in [username, password]) {
      expect(
        tester.getBottomRight(field).dy,
        lessThanOrEqualTo(bodyHeight(tester, const Size(400, 800), 1.0)),
        reason: 'a phone keeps both credential fields on its first screenful',
      );
    }
    // One column: the explanation below the password field still sits under it
    // rather than beside the form, which is the whole difference between the
    // two layouts.
    final capsLock = find.bySemanticsLabel(
      'Check that Caps Lock is off before signing in.',
    );
    expect(capsLock, findsOneWidget);
    expect(
      tester.getTopLeft(capsLock).dy,
      greaterThan(tester.getBottomRight(password).dy),
      reason: 'the narrow layout leaves each explanation under its field',
    );
  });
}
