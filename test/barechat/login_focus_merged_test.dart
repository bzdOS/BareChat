// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The deferred l10n bundles are loaded once, outside any test's fake-async
  // zone, so no test depends on which one ran first in the process.
  setUpAll(() async {
    await L10n.delegate.load(const Locale('en'));
    await L10n.delegate.load(const Locale('ru'));
  });

  group('login_initial_focus_test.dart', () {
    // The remembered-server test writes into AppSettings' cached store, which
    // outlives the test; clear it so the next group starts with no server.
    tearDown(() async {
      await AppSettings.store.clear();
    });

    // Where the login screen puts the focus on the first frame: the empty address
    // field when nothing is remembered (so address, login, password is the natural
    // Tab order), the login field when a server is remembered; the address is never
    // left selected.

    Future<void> _open(WidgetTester tester, Map<String, Object> prefs) async {
      SharedPreferences.setMockInitialValues(prefs);
      await AppSettings.init(loadWebConfigFile: false);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCLogin(),
        ),
      );
      await tester.pumpAndSettle();
    }

    TextField _field(WidgetTester tester, Key k) =>
        tester.widget<TextField>(find.byKey(k));
    testWidgets('nothing remembered: first frame focuses the empty address, '
        'Tab walks address -> username -> password', (tester) async {
      await _open(tester, {});
      final server = _field(tester, LoginKeys.homeserver);
      expect(server.controller!.text, isEmpty);
      expect(server.focusNode!.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        _field(tester, LoginKeys.username).focusNode!.hasPrimaryFocus,
        isTrue,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        _field(tester, LoginKeys.password).focusNode!.hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets('remembered server: first frame focuses username, address '
        'not selected', (tester) async {
      await _open(tester, {'barechat_last_homeserver': 'http://hs.example'});
      final user = _field(tester, LoginKeys.username);
      final server = _field(tester, LoginKeys.homeserver);
      expect(server.controller!.text, 'http://hs.example');
      expect(user.focusNode!.hasPrimaryFocus, isTrue);
      expect(server.focusNode!.hasFocus, isFalse);
      expect(server.controller!.selection.isCollapsed, isTrue);
    });
  });

  group('login_fields_keyboard_up_test.dart', () {
    // Launch on a narrow phone with the soft keyboard already up (the first field
    // is focused on open) and a plain-http server shown: the server, username and
    // password fields must all be on screen and hit-testable at once, together
    // with the pinned sign-in button. A field below the fold is also missing from
    // the accessibility tree, so a driver reading the tree sees two fields instead
    // of three and types the credentials into the wrong ones.
    testWidgets('all three fields and the button visible, keyboard up, http', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
      tester.view.physicalSize = const Size(400, 898);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 392);
      // The status bar: with the 56 app bar the body starts at y=126, as in the
      // device dump.
      tester.view.padding = const FakeViewPadding(top: 70);
      tester.view.viewPadding = const FakeViewPadding(top: 70);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      Widget app(Widget home) => MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        // The stand phone renders its fields 72px high instead of 56: a larger
        // system font, as many phones run.
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: home,
      );
      await tester.pumpWidget(app(const SizedBox()));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(const BCLogin()));
      for (var i = 0; i < 20 && find.byType(BCLogin).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      for (final key in [
        'login_homeserver_field',
        'login_username_field',
        'login_password_field',
        'login_sign_in_button',
      ]) {
        expect(
          find.byKey(ValueKey(key)).hitTestable(),
          findsOneWidget,
          reason:
              '$key is not on screen with the keyboard up: '
              '${find.byKey(ValueKey(key)).evaluate().isEmpty ? "absent" : tester.getRect(find.byKey(ValueKey(key)))}',
        );
      }
    });
  });

  group('login_button_live_after_typing_test.dart', () {
    // A sign-in button that is drawn but does nothing.
    //
    // The button's enabled state is decided while the screen builds: it reads the
    // two controllers and hands `onPressed: null` to the framework when either is
    // empty. A TextEditingController does not notify its listener's widget tree
    // when its text changes — the field repaints itself, but the button does not
    // re-evaluate. So the state the button captured can be older than what the
    // user has typed, and a button that LOOKS like it is there takes no input.
    //
    // That is what "the button's pixels are on screen and the network is silent"
    // looks like from the outside: pressing it produces no request at all, which is
    // not a server problem and not a TLS problem — the request is never made.
    //
    // This test types through the platform's own input path, the way a keyboard
    // does, and then asks the button whether it would do anything.
    Future<void> pumpLogin(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await AppSettings.init(loadWebConfigFile: false);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCLogin(),
        ),
      );
      await tester.pumpAndSettle();
    }

    ButtonStyleButton signInButton(WidgetTester tester) =>
        tester.widget<ButtonStyleButton>(find.byKey(LoginKeys.signIn));

    testWidgets('the sign-in button becomes live once both fields have text', (
      tester,
    ) async {
      await pumpLogin(tester);

      final username = find.byKey(LoginKeys.username);
      expect(
        username,
        findsOneWidget,
        reason: 'the form is built once the preferences answer lands',
      );

      // Type the way a keyboard does: through the platform input path, one
      // field at a time, with a pump between — no setState, no rebuild of the
      // screen by hand.
      await tester.tap(username);
      await tester.pump();
      tester.testTextInput.enterText('alice');
      await tester.pump();
      await tester.tap(find.byKey(LoginKeys.password));
      await tester.pump();
      tester.testTextInput.enterText('hunter2');
      await tester.pump();

      // ignore: avoid_print
      print(
        'LOGIN button enabled=${signInButton(tester).onPressed != null} '
        'userText="${tester.widget<TextField>(username).controller?.text}" '
        'passwordLen='
        '${tester.widget<TextField>(find.byKey(LoginKeys.password)).controller?.text.length}',
      );

      expect(
        signInButton(tester).onPressed,
        isNotNull,
        reason:
            'both fields hold text, so pressing the button has to do '
            'something. A null onPressed here is why a login produces no request '
            'at all — nothing is sent, so no amount of server-side correctness '
            'can help',
      );
    });
  });
}
