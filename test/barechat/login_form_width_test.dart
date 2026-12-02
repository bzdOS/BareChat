// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpLogin(
    WidgetTester tester, {
    required Size size,
    double pixelRatio = 1.0,
    bool keyboardUp = false,
    double keyboardLogical = 0.0,
  }) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = pixelRatio;
    if (keyboardUp) {
      tester.view.viewInsets = FakeViewPadding(
        bottom: keyboardLogical * pixelRatio,
      );
    }
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('portrait 360: every field <= 480 wide and Sign in in tree', (
    tester,
  ) async {
    await pumpLogin(tester, size: const Size(360, 640));
    for (final key in const [
      'login_homeserver_field',
      'login_username_field',
      'login_password_field',
    ]) {
      final finder = find.byKey(ValueKey(key));
      expect(finder, findsOneWidget, reason: '$key missing');
      final rect = tester.getRect(finder);
      expect(
        rect.width,
        lessThanOrEqualTo(480.0),
        reason: '$key too wide: $rect',
      );
    }
    expect(find.byKey(LoginKeys.signIn), findsOneWidget);
  });

  testWidgets('landscape 800: every field <= 480 wide and Sign in in tree', (
    tester,
  ) async {
    await pumpLogin(tester, size: const Size(800, 360));
    for (final key in const [
      'login_homeserver_field',
      'login_username_field',
      'login_password_field',
    ]) {
      final finder = find.byKey(ValueKey(key));
      expect(finder, findsOneWidget, reason: '$key missing');
      final rect = tester.getRect(finder);
      expect(
        rect.width,
        lessThanOrEqualTo(480.0),
        reason: '$key too wide: $rect',
      );
    }
    expect(find.byKey(LoginKeys.signIn), findsOneWidget);
  });

  testWidgets('portrait 360 with keyboard: Sign in in tree and on screen', (
    tester,
  ) async {
    await pumpLogin(
      tester,
      size: const Size(360, 640),
      keyboardUp: true,
      keyboardLogical: 260.0,
    );
    final button = find.byKey(LoginKeys.signIn);
    expect(button, findsOneWidget);
    // The button must be reachable (in tree); scroll if needed.
    final scroller = find.ancestor(
      of: button,
      matching: find.byType(Scrollable),
    );
    if (scroller.evaluate().isNotEmpty) {
      await tester.scrollUntilVisible(button, 500.0, scrollable: scroller.first);
      await tester.pumpAndSettle();
    }
    final rect = tester.getRect(button);
    final visibleBottom = tester.getSize(find.byType(MaterialApp)).height - 260.0;
    expect(rect.top, greaterThanOrEqualTo(0.0));
    expect(rect.bottom, lessThanOrEqualTo(visibleBottom + 1.0));
  });
}
