// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_LOGIN_SIGN_IN_FOCUS_RING_TEST
// purpose: The Sign in button carries a visible focus ring — the theme's
//   primary color, the same stroke a focused text field shows — whenever
//   keyboard navigation lands on it, and the ring stays transparent while
//   the button is unfocused.
// intent: The acceptance property is the ring's border color in the
//   widget tree, not the absence of a crash: focused → colorScheme.primary,
//   unfocused → transparent, driven purely by Tab/Shift+Tab key events.
// END_LOGIN_SIGN_IN_FOCUS_RING_TEST
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginIds, LoginKeys;

Color _ringColor(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find.byKey(LoginKeys.signInFocusRing),
  );
  return ((box.decoration as BoxDecoration).border as Border).top.color;
}

Future<void> _pumpLogin(WidgetTester tester) async {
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

  // The button is disabled until both fields are filled, and a disabled
  // button is not focusable by design; type them, as a user would.
  await tester.enterText(
    find.byKey(LoginKeys.username),
    'bob',
  );
  await tester.enterText(
    find.byKey(LoginKeys.password),
    'secret',
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
  });

  testWidgets('the ring and the button are separate semantics nodes', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pumpLogin(tester);
    for (final id in [LoginIds.signInFocusRing, LoginIds.signIn]) {
      expect(
        find.semantics.byPredicate(
          (n) => !n.isMergedIntoParent && n.getSemanticsData().identifier == id,
        ),
        findsOne,
        reason: id,
      );
    }
    handle.dispose();
  });

  testWidgets('Tab onto Sign in: the ring turns the theme primary', (
    tester,
  ) async {
    await _pumpLogin(tester);

    // Password field holds focus, the button does not: the ring must be
    // invisible, i.e. fully transparent, not merely thin or faint.
    expect(
      _ringColor(tester),
      Colors.transparent,
      reason: 'the ring must be transparent while the button is unfocused',
    );

    // Keyboard navigation: Tab from the password field onto Sign in.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    final signInBtn = tester.widget<FilledButton>(
      find.byKey(LoginKeys.signIn),
    );
    expect(
      signInBtn.focusNode!.hasFocus,
      isTrue,
      reason: 'Tab from password should land on Sign in',
    );

    final theme = Theme.of(tester.element(find.byType(BCLogin)));
    expect(
      _ringColor(tester),
      theme.colorScheme.primary,
      reason: 'a focused Sign in button must show the primary focus ring',
    );
  });

  testWidgets('Shift+Tab off Sign in: the ring clears back to transparent', (
    tester,
  ) async {
    await _pumpLogin(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final signInBtn = tester.widget<FilledButton>(
      find.byKey(LoginKeys.signIn),
    );
    expect(signInBtn.focusNode!.hasFocus, isTrue);

    // Keyboard navigation back: focus returns to the password field and
    // the button's ring must clear, not linger.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
    await tester.pump();

    expect(
      signInBtn.focusNode!.hasFocus,
      isFalse,
      reason: 'Shift+Tab should move focus back to the password field',
    );
    expect(
      _ringColor(tester),
      Colors.transparent,
      reason: 'the ring must clear once the button loses focus',
    );
  });
}
