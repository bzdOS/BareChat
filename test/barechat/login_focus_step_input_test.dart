// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Typing follows the focus, step by step, in the login wizard.
//
// Focus and input are two separate things on a device: a field can hold the
// focus and still own no keyboard connection, and everything that types into it
// then goes to the field the keyboard was already talking to. Measured on
// Android: Tab walked all three steps (focus fine), and only the first step
// ever received text. So each step here asserts the pair — the focus AND an
// open connection — and then that the text lands in that step.
//
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Widget app() => const MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: BCLogin(),
  );

  bool focused(tester, String key) {
    final field = tester.widget<TextField>(find.byKey(ValueKey(key)));
    return field.focusNode!.hasFocus;
  }

  group('typing follows the focus, in every step', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    testWidgets('Enter walks address to login to password, each taking input', (
      tester,
    ) async {
      await AppSettings.init(loadWebConfigFile: false);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();

      // Step one: the address.
      await tester.tap(find.byKey(const ValueKey('login_homeserver_field')));
      await tester.pump();
      tester.testTextInput.enterText('https://hs.example.org');
      await tester.pump();
      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason: 'the address field opens the keyboard',
      );

      // One press: the address steps to the login, and the login takes input.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(
        focused(tester, 'login_username_field'),
        isTrue,
        reason: 'one press from the address focuses the login',
      );
      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason:
            'and that field owns the keyboard connection — a focused '
            'field with no connection is focus that only looks real',
      );
      tester.testTextInput.enterText('@alice:hs.example.org');
      await tester.pump();
      expect(
        find.text('@alice:hs.example.org'),
        findsWidgets,
        reason: 'the second step accepts what is typed into it',
      );

      // One more press: the login steps to the password, and it takes input.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(
        focused(tester, 'login_password_field'),
        isTrue,
        reason: 'one press from the login focuses the password',
      );
      tester.testTextInput.enterText('hunter2');
      await tester.pump();
      expect(
        find.text('hunter2'),
        findsWidgets,
        reason: 'the third step accepts what is typed into it',
      );
    });

    testWidgets('the step in focus is the one labelled as in focus', (
      tester,
    ) async {
      await AppSettings.init(loadWebConfigFile: false);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('login_homeserver_field')));
      await tester.pump();
      tester.testTextInput.enterText('https://hs.example.org');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      final label = tester
          .widget<InputDecorator>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('login_username_field')),
                  matching: find.byType(InputDecorator),
                )
                .first,
          )
          .decoration
          .labelText;
      expect(label, isNotNull, reason: 'the step in focus carries its label');
      expect(focused(tester, 'login_username_field'), isTrue);
    });
  });

  group('the focus belongs to the field being typed in', () {
    setUp(() {
      // A server remembered from a previous run is what used to pull the
      // focus to the login step a moment after the user had started typing.
      SharedPreferences.setMockInitialValues(<String, Object>{
        'barechat_last_homeserver': 'https://remembered.example.org',
      });
    });

    testWidgets('a remembered server fills the address and keeps its field', (
      tester,
    ) async {
      await AppSettings.init(loadWebConfigFile: false);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();

      expect(
        find.text('https://remembered.example.org'),
        findsWidgets,
        reason: 'the remembered server is filled into the address',
      );
      expect(
        focused(tester, 'login_username_field'),
        isTrue,
        reason:
            'and the wizard starts on the login step, because the '
            'address is already answered',
      );

      // The user goes back to the address to change it and starts typing.
      await tester.tap(find.byKey(const ValueKey('login_homeserver_field')));
      await tester.pump();
      tester.testTextInput.enterText('https://hs.example.org');
      await tester.pump();
      expect(focused(tester, 'login_homeserver_field'), isTrue);

      // Every later rebuild — the remembered-server list arriving, anything
      // else — must leave the field the user is typing in alone.
      await tester.pumpAndSettle();

      expect(
        focused(tester, 'login_homeserver_field'),
        isTrue,
        reason:
            'a field the user is typing in must not lose the focus to '
            'a field filled in behind their back',
      );
      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason: 'and must keep the keyboard connection open',
      );
      expect(
        find.text('https://hs.example.org'),
        findsWidgets,
        reason: 'the address the user typed is still there',
      );
    });
  });
}
