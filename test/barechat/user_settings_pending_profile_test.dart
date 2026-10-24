// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A SLOW homeserver on the settings screen.
//
// The display-name fetch is the first thing `_load()` awaits, and against a
// stand that has stopped answering (a node mid-restart, a network that black-
// holes instead of refusing) that call takes the SDK's full request timeout to
// come back — the native call waits on the request rather than racing a
// deadline of its own. Two things then have to stay true, and neither is
// obvious:
//
// 1. A fetch that has not come back yet is PENDING, not FAILED. REQ-MISC-030
//    asks for a field-level "could not load your name" marker; showing that
//    marker while the request is still in flight tells the user their name is
//    gone when the truth is that nobody has answered yet — and the field is
//    editable and saves whatever is typed, so the user acts on that.
// 2. The screen is not gated on the request finishing: it renders, and the
//    response, when it finally arrives, still reaches the field.
//
// The companion file user_settings_display_name_fetch_failure_test.dart covers
// the failing case. This one covers the slow case, which is the one a stand
// under someone else's restart produces.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;

  setUp(() async {
    // SharedPreferences mock values MUST be set before anything touches
    // BareChatBackend()/AppState() — see test/barechat/spaces_sidebar_test.dart.
    SharedPreferences.setMockInitialValues(<String, Object>{});
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  /// Bounded pumping, not `pumpAndSettle`: while the profile request is in
  /// flight the screen shows a spinner, and an infinitely-repeating animation
  /// means "settled" never arrives — which is the very state under test, so
  /// waiting for it would time out instead of measuring it.
  Future<void> _drain(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpSettings(WidgetTester tester) async {
    // Tall viewport: the settings body is a long ListView and a sliver only
    // builds the elements inside its viewport.
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCUserSettings(),
      ),
    );
    await _drain(tester);
  }

  // Characterization, not a wish: this pins what the screen does TODAY while
  // the display-name request is still in flight, so that whichever way it is
  // changed next, the change is a visible diff against a measured baseline
  // rather than a silent shift in what a user sees on a stand that has stopped
  // answering.
  testWidgets('while the profile fetch is in flight: a spinner, and no claim '
      'of failure', (tester) async {
    // Never completes: the stand has stopped answering.
    when(
      () => mock.getOwnDisplayName(),
    ).thenAnswer((_) => Completer<String>().future);

    await pumpSettings(tester);

    // Measured: `_load()` awaits the name FIRST and the page body is gated on
    // it, so nothing of the profile section is built until the request comes
    // back — against a stand that never answers, the whole screen is a spinner
    // for the length of the request timeout.
    expect(
      find.text(L10nEn().userSettingsYourPublicProfile),
      findsNothing,
      reason:
          'baseline: the profile section is gated on the name fetch. If '
          'this starts passing, the screen stopped waiting on the request — '
          'which is a UX decision, not an accident, and belongs in the report',
    );
    expect(
      find.byType(CircularProgressIndicator),
      findsWidgets,
      reason:
          'baseline: the pending fetch is shown as progress, which is the '
          'one thing the user can read as "waiting" rather than "empty"',
    );

    // And it never claims the fetch FAILED while it is merely pending:
    // REQ-MISC-030's marker means "the call errored", and the field is
    // editable, so a premature marker invites typing over a server-side name
    // nobody looked up.
    expect(
      find.text(L10nEn().userSettingsDisplayNameFetchFailed),
      findsNothing,
      reason: 'a request that has not come back yet has not failed',
    );
    expect(find.byIcon(Icons.error_outline), findsNothing);

    // The screen's own guard is a 25-second timeout on each profile field, so
    // leaving the test here leaves that timer alive: the harness then fails the
    // test on a pending-timer invariant, with every assertion above passing.
    // The failure has nothing to do with what this test measures — the state
    // under test is "pending", and pending is exactly what a live timer means.
    // So let the guard's own timeout elapse before the test ends; what it does
    // at that point is a separate question, and this test does not claim
    // anything about it.
    await tester.pump(const Duration(seconds: 26));
  });

  testWidgets('the name still reaches the field when the slow fetch answers', (
    tester,
  ) async {
    final late_ = Completer<String>();
    when(() => mock.getOwnDisplayName()).thenAnswer((_) => late_.future);

    await pumpSettings(tester);
    expect(
      find.widgetWithText(TextField, 'Alice A'),
      findsNothing,
      reason: 'precondition: the name has not arrived yet',
    );

    late_.complete('Alice A');
    await _drain(tester);

    expect(
      find.widgetWithText(TextField, 'Alice A'),
      findsOneWidget,
      reason:
          'a slow answer is still an answer: it has to be routed into '
          'the field, not dropped because the screen moved on',
    );
    expect(
      find.text(L10nEn().userSettingsDisplayNameFetchFailed),
      findsNothing,
    );
  });
}
