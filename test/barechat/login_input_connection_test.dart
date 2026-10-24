// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Does the login screen keep the input connection it opened?
//
// The device symptom: a field takes focus, the IME comes up (insets 453), and
// a couple of hundred milliseconds later the client itself sends
// TextInput.hide — the platform ends up serving no input connection at all
// (mServedInputConnection=null) while the field still reports itself focused.
// Something in the app closed the connection after it opened.
//
// The question is answerable without a device. Flutter's test binding records
// which client the text input channel currently serves, so:
//
//   * tap the field            -> a client must exist (this is the IME request)
//   * let the screen settle    -> the client must STILL exist
//
// The screen's startup work is asynchronous — SharedPreferences, a homeserver
// list fetch — and each of those answers lands with a rebuild. If one of those
// rebuilds recycles the field's state, the connection closes with it, which is
// exactly the sequence above.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  testWidgets(
    'the input connection opened by a tap survives the screen settling',
    (tester) async {
      await pumpLogin(tester);
      final username = find.byKey(const ValueKey('login_username_field'));
      expect(username, findsOneWidget);

      await tester.tap(username);
      await tester.pump();

      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason:
            'tapping a field must ask the platform for the keyboard; no '
            'client means no IME request at all',
      );

      // The screen's startup work answers here: preferences, then the homeserver
      // list fetch (which fails and is swallowed). Both answer with a rebuild.
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();

      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason:
            'the connection must outlive the async startup rebuilds — a '
            'rebuild that recycles the field closes it, and the platform then '
            'serves nothing while the field still looks focused',
      );
    },
  );

  testWidgets('typing reaches the field after those rebuilds', (tester) async {
    await pumpLogin(tester);
    final username = find.byKey(const ValueKey('login_username_field'));

    await tester.tap(username);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();

    await tester.enterText(username, 'alice');
    expect(
      find.text('alice'),
      findsWidgets,
      reason: 'a closed connection means the keystrokes go nowhere',
    );
  });

  // The device's 207 ms is suspiciously close to how long a real preferences
  // read takes: on a phone SharedPreferences resolves from disk, so the
  // callback that moves focus to the username field can land AFTER the tap —
  // while in this test the mock resolves in a microtask, always before. This
  // group moves the answer past the tap and reads what that does.
  group('a preferences answer that lands after the tap', () {
    const prefsChannel = MethodChannel('plugins.flutter.io/shared_preferences');

    Future<void> answerPrefsAfter(
      WidgetTester tester, {
      required Duration delay,
      String? savedHomeserver,
    }) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(prefsChannel, null));
      messenger.setMockMethodCallHandler(prefsChannel, (call) async {
        if (call.method == 'getAll') {
          await Future<void>.delayed(delay);
          return <String, Object>{
            if (savedHomeserver != null)
              'flutter.barechat_last_homeserver': savedHomeserver,
          };
        }
        return null;
      });
    }

    Future<void> buildLoginWaitingForPrefs(
      WidgetTester tester, {
      required Duration delay,
      String? savedHomeserver,
    }) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await answerPrefsAfter(
        tester,
        delay: delay,
        savedHomeserver: savedHomeserver,
      );
      await AppSettings.init(loadWebConfigFile: false);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCLogin(),
        ),
      );
      await tester.pump();
    }

    testWidgets('the form does not exist until the answer lands', (
      tester,
    ) async {
      await buildLoginWaitingForPrefs(
        tester,
        delay: const Duration(milliseconds: 400),
      );
      final username = find.byKey(const ValueKey('login_username_field'));

      // Measured: with the preferences read still outstanding there is no
      // field to tap. The screen waits for it, so on a real device a slow
      // prefs read delays the FORM — and a late answer can never land after a
      // tap, because until it lands there is nothing to tap. That closes the
      // timing the device's 207 ms seemed to point at.
      expect(
        username,
        findsNothing,
        reason: 'the fields are behind the preferences read',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(
        username,
        findsOneWidget,
        reason: 'and appear as soon as it arrives',
      );
    });

    testWidgets('after the tap, a saved homeserver takes nothing away', (
      tester,
    ) async {
      await buildLoginWaitingForPrefs(
        tester,
        delay: const Duration(milliseconds: 400),
        savedHomeserver: 'https://example.org',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      final username = find.byKey(const ValueKey('login_username_field'));
      await tester.tap(username);
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isTrue);

      // This layout has one field in its tree — the homeserver and password
      // keys find nothing here — and it is the very field the answer asks for
      // focus, so the answer's only move is a focus request for the field the
      // tap already focused. The device's dump shows that same field focused.
      // Whatever else happens on a phone, this is not it.
      await tester.pump(const Duration(milliseconds: 1000));
      await tester.pumpAndSettle();
      final node = tester.widget<TextField>(username).focusNode;
      // ignore: avoid_print
      print(
        'LATE-PREFS saved=yes focus=${node?.hasFocus} '
        'hasAnyClients=${tester.testTextInput.hasAnyClients}',
      );
      expect(tester.testTextInput.hasAnyClients, isTrue);
      expect(node?.hasFocus, isTrue);
    });
  });
}
