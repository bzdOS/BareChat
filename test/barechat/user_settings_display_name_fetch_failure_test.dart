// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-030 (split out of REQ-MISC-028): a homeserver that errors on the
// own-display-name lookup used to leave `_load()` writing only a debugPrint,
// so the field rendered empty with zero indication the fetch failed — visually
// identical to the user genuinely having no display name set. Because the
// field is editable and saves whatever is typed, that ambiguity risks a user
// who sees it blank typing over a real server-side name without ever knowing
// the fetch had failed.
//
// This test mounts the REAL `BCUserSettings` widget for the same reason
// user_settings_partial_profile_failure_test.dart (REQ-MISC-028) does: the
// thing under test is precisely what `_load()`/`build()` do with a failing
// backend call, so a faithful reproduction would prove nothing. Same
// `BareChatBackend.injectTestBackend` seam, same mock shape.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const unrecognised =
      'getOwnDisplayName failed: [404/M_UNRECOGNIZED] '
      'Unrecognized request';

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

  Future<void> pumpSettings(WidgetTester tester) async {
    // Tall viewport: the settings body is a long ListView and a sliver only
    // builds the elements inside its viewport, so a default 600px-tall test
    // window would hide sections that really are present.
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
    // gen-l10n uses deferred loading in this project (l10n.yaml:
    // use-deferred-loading: true), so one pump() is not enough.
    await tester.pumpAndSettle();
  }

  // covers: REQ-MISC-030
  group(
    'REQ-MISC-030: a failing display-name fetch is visible on the field',
    () {
      testWidgets(
        'shows a field-level indicator distinct from genuinely-empty',
        (tester) async {
          when(
            () => mock.getOwnDisplayName(),
          ).thenThrow(Exception(unrecognised));

          await pumpSettings(tester);

          // The field-level indicator this entry requires.
          expect(
            find.text(L10nEn().userSettingsDisplayNameFetchFailed),
            findsOneWidget,
            reason:
                'the display-name field should carry a fetch-failure indicator',
          );
          expect(
            findGlyph(BCIcons.alert),
            findsOneWidget,
            reason: 'a visible icon should back the text indicator',
          );

          // Must NOT also claim the user genuinely has no name set — that
          // reading is what makes a blank field look safe to type over.
          expect(
            find.text(L10nEn().userSettingsSetADisplayName),
            findsNothing,
            reason:
                'the genuinely-empty hint must not co-occur with the '
                'fetch-failure indicator, or the two contradict each other',
          );

          // Regression check against REQ-MISC-028: the rest of the page must
          // still render normally, not fall back to a whole-page error.
          expect(
            find.text(L10nEn().userSettingsYourPublicProfile),
            findsOneWidget,
            reason: 'the profile section should still render (REQ-MISC-028)',
          );
          expect(
            find.textContaining('M_UNRECOGNIZED'),
            findsNothing,
            reason: 'the raw endpoint failure must not surface as page content',
          );
          expect(
            find.byType(CircularProgressIndicator),
            findsNothing,
            reason: '_loading must be cleared even when the name fetch failed',
          );
        },
      );

      testWidgets('a genuinely working fetch shows no failure indicator', (
        tester,
      ) async {
        // Negative control: without this, a version that ALWAYS shows the
        // indicator (regardless of success/failure) would also pass the test
        // above.
        when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice A');

        await pumpSettings(tester);

        expect(
          find.widgetWithText(TextField, 'Alice A'),
          findsOneWidget,
          reason: 'the fetched display name should reach the name field',
        );
        expect(
          find.text(L10nEn().userSettingsDisplayNameFetchFailed),
          findsNothing,
          reason: 'no failure indicator when the fetch actually succeeded',
        );
        expect(findGlyph(BCIcons.alert), findsNothing);
      });

      testWidgets('a genuinely empty (but successfully fetched) name shows no '
          'failure indicator either', (tester) async {
        // The other negative control, in the direction REQ-MISC-030's own
        // `verify` text calls out explicitly: "the empty state shown when the
        // lookup succeeds and the user genuinely has no name set" must not
        // also show the failure indicator. `getOwnDisplayName()` returns
        // `Future<String>` (non-nullable) -- a homeserver reports "no display
        // name" as an empty string, not null -- so that is what a genuine
        // success-with-no-name looks like at this call site.
        when(() => mock.getOwnDisplayName()).thenAnswer((_) async => '');

        await pumpSettings(tester);

        final field = tester.widget<TextField>(find.byType(TextField).first);
        expect(
          field.controller!.text,
          isEmpty,
          reason:
              'the field should be blank for a genuine empty name, same '
              'as before this fix',
        );
        expect(
          find.text(L10nEn().userSettingsDisplayNameFetchFailed),
          findsNothing,
          reason: 'a genuinely empty name is not a fetch failure',
        );
        expect(findGlyph(BCIcons.alert), findsNothing);
      });
    },
  );
}
