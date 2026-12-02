// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The login form on a tablet in landscape.
//
// The target view: ONE column, at most 480 logical pixels wide, centered;
// the sign-in buttons reachable by scrolling with the keyboard up; Enter in
// the password field submits. The device facts behind it: on a 1280x800
// tablet held sideways the form split into two columns (server field on the
// right, text on the left), and after scrolling to the very bottom the sign-in
// buttons were not in the tree at all — the scroll view ended at the password
// field — and Enter in the password field sent nothing.
//
// Geometry is the device's own: 1280x800 physical at 240dpi = 853x533
// logical, with a 300-logical-pixel keyboard where one is up.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

/// Counts login attempts and then stops: the form must come back with an
/// error, never reaching the post-login tail, so the test stays hermetic.
class _CountingBackend implements MatrixBackend {
  int logins = 0;

  @override
  Future<String> discoverHomeserver(String input) async => input;

  @override
  Future<void> login(String homeserver, String user, String password) async {
    logins++;
    throw Exception('fake-stop-after-count');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const physical = Size(1280, 800);
  const ratio = 1.5;
  const keyboardLogical = 300.0;

  Future<void> pumpLogin(WidgetTester tester, {bool keyboardUp = false}) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
    tester.view.physicalSize = physical;
    tester.view.devicePixelRatio = ratio;
    tester.view.viewInsets = FakeViewPadding(
      bottom: keyboardUp ? keyboardLogical * ratio : 0.0,
    );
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

  Future<void> typeInto(WidgetTester tester, String key, String text) async {
    final field = find.byKey(ValueKey(key));
    await tester.tap(field);
    await tester.pump();
    tester.testTextInput.enterText(text);
    await tester.pump();
  }

  testWidgets('landscape tablet is one column at most 480 wide', (
    tester,
  ) async {
    await pumpLogin(tester);

    final button = find.byKey(LoginKeys.signIn);
    expect(
      button,
      findsOneWidget,
      reason: 'the sign-in button is in the tree without scrolling',
    );
    final rect = tester.getRect(button);
    expect(
      rect.width,
      lessThanOrEqualTo(480.0),
      reason: 'one centered column of at most 480px, not a wide row: $rect',
    );
    final screenWidth = tester.getSize(find.byType(MaterialApp)).width;
    expect(
      rect.left,
      closeTo((screenWidth - rect.width) / 2, 2.0),
      reason: 'the column is centered: $rect on $screenWidth',
    );
  });

  testWidgets('with the keyboard up, the sign-in button survives a full '
      'scroll and stays hit-testable', (tester) async {
    await pumpLogin(tester, keyboardUp: true);

    // The height-loss stimulus, as in task/ime-input-fix: the keyboard takes
    // real height while everything else stays put.
    final button = find.byKey(LoginKeys.signIn);
    final scroller = find.ancestor(
      of: button,
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(button, 500.0, scrollable: scroller.first);
    await tester.pumpAndSettle();

    // In the tree, above the keyboard, and tappable: on the device the
    // button was in neither after a full scroll.
    final rect = tester.getRect(button);
    final visibleBottom =
        tester.getSize(find.byType(MaterialApp)).height - keyboardLogical;
    expect(rect.top, greaterThanOrEqualTo(0.0));
    expect(
      rect.bottom,
      lessThanOrEqualTo(visibleBottom),
      reason:
          'after scrolling to the very bottom the sign-in button must '
          'sit above the keyboard: $rect, keyboard starts at $visibleBottom',
    );
    await tester.tap(button);
    await tester.pump();
  });

  testWidgets('Enter in the password field attempts a login', (tester) async {
    final backend = _CountingBackend();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    await pumpLogin(tester);

    await typeInto(
      tester,
      'login_homeserver_field',
      'http://10.0.2.2:8008',
    );
    await typeInto(tester, 'login_username_field', 'auditlinux1');
    await typeInto(tester, 'login_password_field', 'irrelevant');
    await tester.pumpAndSettle();

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    // ignore: avoid_print
    print('LOGIN enterSubmits logins=${backend.logins}');
    expect(
      backend.logins,
      1,
      reason:
          'Enter in the password field must attempt the login once — '
          'on the device it sent nothing at all',
    );
  });

  testWidgets('with the keyboard up, Enter in the password field still '
      'attempts a login', (tester) async {
    // on the device the form sits under a ~250-logical-px
    // viewport once the keyboard is up, and there Enter in the password
    // field sent nothing at all — the same stop-fact as the missing
    // button. The submit must not depend on the viewport at all.
    final backend = _CountingBackend();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    await pumpLogin(tester, keyboardUp: true);

    // With the keyboard up the body is ~233px and every field below the
    // first sits under the fold; a tap there lands on whatever is
    // actually on screen, so scroll to each field before typing.
    Future<void> scrollTo(String key) async {
      final field = find.byKey(ValueKey(key));
      final scroller = find.ancestor(
        of: field,
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(field, 500.0, scrollable: scroller.first);
      await tester.pumpAndSettle();
    }

    await scrollTo('login_homeserver_field');
    await typeInto(
      tester,
      'login_homeserver_field',
      'http://10.0.2.2:8008',
    );
    await scrollTo('login_username_field');
    await typeInto(tester, 'login_username_field', 'auditlinux1');
    await scrollTo('login_password_field');
    await typeInto(tester, 'login_password_field', 'irrelevant');
    await tester.pumpAndSettle();

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    // ignore: avoid_print
    print('LOGIN enterSubmits-keyboardUp logins=${backend.logins}');
    expect(
      backend.logins,
      1,
      reason:
          'Enter must attempt the login once even with the keyboard '
          'up — on the device it sent nothing',
    );
  });
}
