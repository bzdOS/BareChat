// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-025 (VoiceOver/screen-reader support): the login form's inline
// error banner had a bare icon-only dismiss (the close icon) IconButton with no
// Tooltip at all — a VoiceOver user would hear only "button" for it, with no
// indication of what it does. This test reaches that banner the same
// hermetic way login_display_name_test.dart reaches the registration form:
// entering a username containing a space fails BCLoginController._submit's
// synchronous "Username can't contain spaces" validation (login.dart:772-775)
// before any network call is attempted, so no backend/network mocking is
// needed to make the error banner (and its dismiss button) appear.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  Future<void> pumpLogin(WidgetTester tester) async {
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
  }

  Future<void> tapAfterScroll(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a validation error shows a dismiss button with a VoiceOver-readable Tooltip',
    (tester) async {
      await pumpLogin(tester);
      await tester.enterText(
        find.byKey(LoginKeys.homeserver),
        'https://example.org',
      );

      await tester.enterText(find.byKey(const ValueKey('login_homeserver_field')), 'https://example.org');
      final userField = find.widgetWithText(TextField, 'Username');
      await tester.scrollUntilVisible(
        userField,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(userField, 'john doe');
      final passField = find.widgetWithText(TextField, 'Password');
      await tester.scrollUntilVisible(
        passField,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(passField, 'some-password');
      await tester.pump();

      await tapAfterScroll(tester, findGlyph(BCIcons.login));

      expect(find.text("Username can't contain spaces"), findsOneWidget);
      expect(find.byTooltip('Dismiss error'), findsOneWidget);
    },
  );

  testWidgets('tapping the tooltipped dismiss button clears the error', (
    tester,
  ) async {
    await pumpLogin(tester);
    await tester.enterText(
      find.byKey(LoginKeys.homeserver),
      'https://example.org',
    );

    await tester.enterText(find.byKey(const ValueKey('login_homeserver_field')), 'https://example.org');
    final userField = find.widgetWithText(TextField, 'Username');
    await tester.scrollUntilVisible(
      userField,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(userField, 'john doe');
    final passField = find.widgetWithText(TextField, 'Password');
    await tester.scrollUntilVisible(
      passField,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(passField, 'some-password');
    await tester.pump();

    await tapAfterScroll(tester, findGlyph(BCIcons.login));
    expect(find.text("Username can't contain spaces"), findsOneWidget);

    await tapAfterScroll(tester, find.byTooltip('Dismiss error'));
    expect(find.text("Username can't contain spaces"), findsNothing);
  });
}
