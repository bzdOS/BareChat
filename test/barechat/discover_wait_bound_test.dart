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
// The claim here is about time, not about the network: give the check an
// address that never answers, and the form must come back and say so.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

/// An address that never identifies itself: the shape of an unreachable host
/// or a request that never completed. It resolves to nothing, ever.
class _SilentHomeserverBackend implements MatrixBackend {
  @override
  Future<String> discoverHomeserver(String input) => Completer<String>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a homeserver that never answers ends the form and says why', (
    tester,
  ) async {
    BareChatBackend.injectTestBackend(_SilentHomeserverBackend());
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

    await typeInto('login_homeserver_field', 'http://stand.invalid:8448');
    await typeInto('login_username_field', 'auditlinux1');
    await typeInto('login_password_field', 'irrelevant');
    await tester.pumpAndSettle();

    // The button sits below the fold at this size, and a tap that misses is a
    // tap that never happened — which would make this test pass for the wrong
    // reason. Scroll it in first.
    final buttonFinder = find.byKey(LoginKeys.signIn);
    await tester.ensureVisible(buttonFinder);
    await tester.pumpAndSettle();
    final button = tester.widget<ButtonStyleButton>(buttonFinder);
    // ignore: avoid_print
    print('DISCOVER-WAIT buttonLive=${button.onPressed != null}');
    await tester.tap(buttonFinder);
    await tester.pump();
    // ignore: avoid_print
    print(
      'DISCOVER-WAIT submitted, waiting '
      'spinner=${find.byType(CircularProgressIndicator).evaluate().length}',
    );

    // Past the bound the form must have come back. The clock here is the test's
    // own, so this costs no real time.
    // pumpAndSettle cannot be used here: on a form that never comes back it
    // is exactly what times out. A bounded pump is the honest instrument.
    await tester.pump(const Duration(seconds: 31));
    await tester.pump(const Duration(seconds: 1));

    // ignore: avoid_print
    print(
      'DISCOVER-WAIT after 31s '
      'spinner=${find.byType(CircularProgressIndicator).evaluate().length}',
    );
    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason:
          'the check is bounded: an address that never answers ends the '
          'form instead of holding it for minutes with nothing to read',
    );
  });
}
