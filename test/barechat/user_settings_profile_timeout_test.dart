// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A profile request that never comes back must not take the Settings screen
// with it, and the sentence it leaves behind must be readable to the end.
//
// Both profile getters are BLOCKING FFI calls: `async` on the Dart side does
// not move them off the calling thread, and the calling thread is the Flutter
// UI thread, so a homeserver that accepted the connection and then went quiet
// used to leave the page spinning with no way out. The native side now bounds
// the wait (PROFILE_FETCH_TIMEOUT in native/barechat_core/src/lib.rs) and the
// Dart side bounds it again above that number (_profileFieldTimeout in
// lib/barechat/ui/user_settings.dart). This test covers the Dart half, which
// needs no network and no server that misbehaves on purpose; the live half —
// that a real round trip finishes inside the native bound — is
// tool/console/profile_fetch_probe.sh.
//
// It mounts the REAL page, like user_settings_partial_profile_failure_test.dart
// and for the same reason: the thing under test is what `_load()` does with a
// call that never returns, and a reproduction of that would prove nothing.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Fake time, a second at a time, until the page's spinner is gone. The bound
  /// itself is not copied into the test: the page has to give up on its own
  /// inside [cap], and the elapsed time is returned so a test can say how long
  /// that took. Fails if the spinner is still there at [cap], which is the
  /// defect (a request that never comes back takes the page with it).
  Future<Duration> pumpUntilGivenUp(
    WidgetTester tester, {
    Duration cap = const Duration(seconds: 60),
  }) async {
    var elapsed = Duration.zero;
    while (find.byType(CircularProgressIndicator).evaluate().isNotEmpty &&
        elapsed < cap) {
      await tester.pump(const Duration(seconds: 1));
      elapsed += const Duration(seconds: 1);
    }
    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason: 'the page still spins after $cap: no bound on the request',
    );
    await tester.pump(const Duration(milliseconds: 100));
    return elapsed;
  }

  late MockMatrixBackend mock;

  setUp(() async {
    // SharedPreferences mock values MUST be set before anything touches
    // BareChatBackend()/AppState() — see user_settings_partial_profile_failure_test.dart.
    SharedPreferences.setMockInitialValues(<String, Object>{});
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  /// A future that never completes: the shape of a homeserver that accepted
  /// the connection and then said nothing.
  Future<String> neverAnswers() => Completer<String>().future;

  Future<void> pumpSettings(
    WidgetTester tester, {
    Size size = const Size(800, 4000),
  }) async {
    // Tall viewport: the settings body is a long ListView and a sliver only
    // builds the elements inside its viewport.
    tester.view.physicalSize = size;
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
    // gen-l10n uses deferred loading in this project (l10n.yaml:
    // use-deferred-loading: true), so one pump() is not enough.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  group('a profile request that never answers', () {
    setUp(() {
      when(() => mock.getOwnDisplayName()).thenAnswer((_) => neverAnswers());
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) => neverAnswers());
    });

    testWidgets('the page stops loading and names the reason on the field', (
      tester,
    ) async {
      await pumpSettings(tester);

      // Before the bound: the spinner is honest — the request is still in
      // flight, and nothing has failed yet.
      expect(
        find.byType(CircularProgressIndicator),
        findsOneWidget,
        reason: 'a request that is still in flight should still show a spinner',
      );

      // Fake time: the guards give up on their own and the page settles. It
      // is a wait (not instant), which is what separates a timeout from a
      // refusal.
      final waited = await pumpUntilGivenUp(tester);
      expect(waited, greaterThan(const Duration(seconds: 1)));

      expect(
        find.byType(CircularProgressIndicator),
        findsNothing,
        reason: 'the load must end even though no response ever arrived',
      );
      expect(
        find.text(L10nEn().userSettingsDisplayNameFetchTimedOut),
        findsOneWidget,
        reason:
            'a silent homeserver is not the same as a refused one, and '
            'the field is the only place that sentence belongs',
      );
    });

    testWidgets('the rest of the Settings screen survives it', (tester) async {
      await pumpSettings(tester);
      await pumpUntilGivenUp(tester);

      // REQ-MISC-028 in its timeout form. That requirement exists because a
      // failing profile fetch replaced the WHOLE body with one error line, so
      // password change, devices and notifications disappeared with it. A
      // homeserver that is merely silent must not get that privilege: the
      // whole-page branch renders a bare Text and no ListView at all.
      expect(
        find.byType(ListView),
        findsWidgets,
        reason: 'a slow profile must not replace the settings body',
      );
      expect(
        find.byType(TextField),
        findsWidgets,
        reason: 'the display-name field is still there to edit and retry',
      );
      expect(
        find.textContaining(L10nEn().userSettingsProfileLoadFailed),
        findsNothing,
        reason: 'the field-level sentence is the one that should be visible',
      );
    });

    testWidgets('the field is switched off, Save is off and Retry is offered', (
      tester,
    ) async {
      await pumpSettings(tester);
      await pumpUntilGivenUp(tester);

      // The unseen server-side name is protected by switching the field and
      // Save off (the page-level notice and the helper sentence say why),
      // and the way out is the Retry button.
      final field = tester.widget<TextField>(find.byType(TextField).first);
      expect(field.enabled, isFalse);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed,
        isNull,
      );
      expect(find.widgetWithText(TextButton, 'Retry'), findsOneWidget);
    });
  });

  group('a profile request the server refuses', () {
    setUp(() {
      when(
        () => mock.getOwnDisplayName(),
      ).thenThrow(Exception('getOwnDisplayName failed: [404/M_UNRECOGNIZED]'));
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    });

    testWidgets('says "could not load", not "did not answer"', (tester) async {
      await pumpSettings(tester);
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.text(L10nEn().userSettingsDisplayNameFetchFailed),
        findsOneWidget,
        reason: 'a refusal is not a timeout and must not borrow its wording',
      );
      expect(
        find.text(L10nEn().userSettingsDisplayNameFetchTimedOut),
        findsNothing,
      );
    });

    testWidgets('settles immediately, with no wait for the timeout', (
      tester,
    ) async {
      await pumpSettings(tester);
      // One frame, no timeout waited: a refusal is known at once, so
      // waiting for the timeout would mean the user stares at a spinner for
      // 25 seconds over a 404.
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('never puts the raw backend text on screen', (tester) async {
      await pumpSettings(tester);
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.textContaining('M_UNRECOGNIZED'),
        findsNothing,
        reason: 'the endpoint error belongs in the log, not in the UI',
      );
      expect(find.textContaining('Exception:'), findsNothing);
    });
  });

  group('the sentence under the field is readable to the end', () {
    setUp(() {
      when(
        () => mock.getOwnDisplayName(),
      ).thenThrow(Exception('refused by the endpoint'));
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    });

    testWidgets('a narrow window wraps it instead of cutting it off', (
      tester,
    ) async {
      // A phone-width viewport: this is where the sentence has to earn its
      // length. `errorText` is rendered by InputDecorator with
      // `overflow: TextOverflow.ellipsis`, so "it looks like the whole
      // sentence" is not something the layout guarantees — it is the thing to
      // measure. `didExceedMaxLines` is the SDK's own "was truncated or
      // ellipsized" flag on the paragraph that drew it.
      await pumpSettings(tester, size: const Size(600, 6000));
      await tester.pump(const Duration(milliseconds: 100));

      final sentence = find.text(L10nEn().userSettingsDisplayNameFetchFailed);
      expect(sentence, findsOneWidget);

      final paragraph = tester.renderObject<RenderParagraph>(sentence);
      expect(
        paragraph.didExceedMaxLines,
        isFalse,
        reason:
            'the error sentence was cut off instead of wrapped, which is '
            'the finding this sentence came from',
      );
      // And it really did have to wrap at this width — otherwise
      // didExceedMaxLines is false for the dull reason that it fitted. One
      // line of this style is `preferredLineHeight` tall; the paragraph is
      // taller than that, so it spans more than one.
      expect(
        paragraph.size.height,
        greaterThan(paragraph.preferredLineHeight),
        reason:
            'at this width the sentence should span more than one line, '
            'so the assertion above is about wrapping rather than fitting',
      );
    });

    testWidgets('and the timeout sentence too', (tester) async {
      when(() => mock.getOwnDisplayName()).thenAnswer((_) => neverAnswers());

      await pumpSettings(tester, size: const Size(600, 6000));
      await pumpUntilGivenUp(tester);

      final sentence = find.text(L10nEn().userSettingsDisplayNameFetchTimedOut);
      expect(sentence, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(sentence);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.size.height, greaterThan(paragraph.preferredLineHeight));
    });
  });
}
