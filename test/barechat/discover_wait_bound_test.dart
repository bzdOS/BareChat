// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Five minutes of nothing is not a diagnosis anyone can read.
//
// Before the form will send a login it checks that the address belongs to a
// homeserver. That check had no bound of its own: it inherited the job wait's
// three thousand polls at a hundred milliseconds, so a homeserver that never
// answers held the form for five minutes with a spinner, no message and no
// line in any log. From the outside that is indistinguishable from an app that
// never sent anything — which is exactly how a login that goes nowhere looks on
// a stand that answers the same credentials from a console.
//
// The bound now lives in the core (barechat_discover_homeserver cuts each
// candidate at 30 s; proven by the Rust test a_silent_candidate_is_cut_at_the_bound).
// The claim here is what the form does with that answer: the core says the
// homeserver timed out, and the form must come back and say so, with no
// spinner left and no wait of its own.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

/// An address that never identifies itself, as the core reports it once its
/// own bound has cut the try: a typed timeout error.
class _SilentHomeserverBackend implements MatrixBackend {
  /// Every input the form handed to discovery, in order.
  final calls = <String>[];

  @override
  Future<String> discoverHomeserver(String input) {
    calls.add(input);
    return Future<String>.error(
    CoreError('Timed out contacting the homeserver', kind: CoreErrorKind.timeout),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a homeserver that never answers ends the form and says why', (
    tester,
  ) async {
    final backend = _SilentHomeserverBackend();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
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

    // Fill the form the way a person does: focus each field and type through
    // the platform's input path. The tap is not decoration — it is what makes
    // the screen rebuild, and the button decides whether it is usable while the
    // screen builds.
    Future<void> typeInto(String key, String text) async {
      final field = find.byKey(ValueKey(key));
      await tester.tap(field);
      await tester.pump();
      tester.testTextInput.enterText(text);
      await tester.pump();
    }

    await typeInto('login_homeserver_field', '127.0.0.1:8449');
    await typeInto('login_username_field', 'auditlinux1');
    await typeInto('login_password_field', 'irrelevant');
    await tester.pumpAndSettle();

    // The button sits below the fold at this size, and a tap that misses is a
    // tap that never happened — which would make this test pass for the wrong
    // reason. Scroll it in first.
    final buttonFinder = find.byKey(LoginKeys.signIn);
    await tester.ensureVisible(buttonFinder);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ButtonStyleButton>(buttonFinder).onPressed,
      isNotNull,
      reason: 'the sign-in button must be live, or the tap below does nothing',
    );
    await tester.tap(buttonFinder);
    await tester.pump();

    // The core answered; the form must have come back by now. A bounded pump,
    // not pumpAndSettle: on a form that never comes back that would hang.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason:
          'the core ended the check: the form must not keep a spinner',
    );
    expect(
      find.text(L10n.of(tester.element(find.byType(BCLogin))).loginErrorTimeout),
      findsOneWidget,
      reason: 'the timeout the core reported must be readable on the form',
    );

    // The form hands the raw text to the core once; the https/http candidates
    // are the core's business (Rust tests in account_flows.rs).
    expect(backend.calls, ['127.0.0.1:8449']);
  });
}
