// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-028: a homeserver that doesn't implement the own-display-name
// lookup (a real one returned 404/M_UNRECOGNIZED for it) used to replace the
// ENTIRE Settings body with a single `Center(child: Text('Error: ...'))` —
// password change, device/E2EE management, notification preferences and
// every other section vanished, none of which depend on the display name
// having loaded. The avatar fetch two lines away in the same `_load()` was
// already non-fatal; the display-name fetch is now handled the same way.
//
// Unlike user_settings_keyboard_test.dart / user_settings_applock_test.dart
// (which document why they use faithful reproductions rather than the real
// page), this test mounts the REAL `BCUserSettings` widget: the thing under
// test is precisely what `_load()` does with a failing backend call, so a
// reproduction would prove nothing. The seam that makes it possible is
// `BareChatBackend.injectTestBackend` (a real @visibleForTesting hook in
// barechat_backend.dart), used the same way backup_page_test.dart does — a
// mock MatrixBackend that throws for `getOwnDisplayName()` alone and
// answers normally for everything else the page touches.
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

  // The exact shape a non-Synapse homeserver returned for this endpoint.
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
    // The one failing call: this is the defect's trigger.
    when(() => mock.getOwnDisplayName()).thenThrow(Exception(unrecognised));
    // Everything else the page's initState reaches answers normally, so a
    // failure here can only come from the display-name path.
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

  // covers: REQ-MISC-028
  group(
    'REQ-MISC-028: a failing display-name fetch is not a whole-page error',
    () {
      testWidgets('the settings body still renders its sections', (
        tester,
      ) async {
        await pumpSettings(tester);

        // The normal body, not the three-way ternary's error branch.
        expect(
          find.byType(ListView),
          findsWidgets,
          reason: 'the settings ListView should still be built',
        );
        expect(
          find.text(L10nEn().userSettingsYourPublicProfile),
          findsOneWidget,
          reason: 'the profile section should still render',
        );
        expect(
          find.byType(CircularProgressIndicator),
          findsNothing,
          reason: '_loading must be cleared even when the name fetch failed',
        );
      });

      testWidgets('no whole-page error message replaces the body', (
        tester,
      ) async {
        await pumpSettings(tester);

        // The page-level error branch renders l10n.errorWithMessage(_error!)
        // with the raw exception text in it. Assert on the message text the
        // failing call produced, so this cannot be satisfied by a merely
        // reworded error widget.
        expect(
          find.textContaining('M_UNRECOGNIZED'),
          findsNothing,
          reason: 'the raw endpoint failure must not surface as page content',
        );
        expect(
          find.text(L10nEn().errorWithMessage('Exception: $unrecognised')),
          findsNothing,
        );
      });

      testWidgets(
        'a genuinely working display-name fetch still populates the field',
        (tester) async {
          // Negative control in the other direction: the non-fatal catch must
          // not be swallowing the success path too. Without this, the two tests
          // above would also pass against a `_load()` that simply never called
          // getOwnDisplayName at all.
          when(
            () => mock.getOwnDisplayName(),
          ).thenAnswer((_) async => 'Alice A');

          await pumpSettings(tester);

          expect(
            find.widgetWithText(TextField, 'Alice A'),
            findsOneWidget,
            reason: 'the fetched display name should reach the name field',
          );
        },
      );
    },
  );
}
