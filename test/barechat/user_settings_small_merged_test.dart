// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The deferred l10n bundles are loaded once, outside any test's fake-async
  // zone, so no test depends on which one ran first in the process.
  setUpAll(() async {
    await L10n.delegate.load(const Locale('en'));
    await L10n.delegate.load(const Locale('ru'));
  });

  group('user_settings_appearance_theme_test.dart', () {
    // The "Appearance" section of the profile settings used to hold two sentences
    // and no control, while the entry to the app theme sat in an unrelated list of
    // buttons far above it. A user who goes looking for the theme under
    // "Appearance" found nothing to press. The theme entry now belongs to that
    // section: below its heading, above the next one, and it opens the theme
    // screen.
    late MockMatrixBackend mock;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      mock = MockMatrixBackend();
      mock.fakeLogin('alice', 'https://example.org');
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice A');
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) async => <Map<String, String>>[]);
      BareChatBackend.injectTestBackend(mock);
    });

    tearDown(BareChatBackend.resetBackend);

    testWidgets(
      'Appearance section has a Theme control that opens the theme screen',
      (tester) async {
        tester.view.physicalSize = const Size(800, 6000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final router = GoRouter(
          routes: [
            GoRoute(path: '/', builder: (c, s) => const BCUserSettings()),
            GoRoute(
              path: '/bc/settings/theme',
              builder: (c, s) => const Scaffold(body: Text('theme screen')),
            ),
          ],
        );
        await tester.pumpWidget(
          MaterialApp.router(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            routerConfig: router,
          ),
        );
        await tester.pumpAndSettle();

        final l10n = L10n.of(tester.element(find.byType(BCUserSettings)));
        final heading = find.text(l10n.appearanceLabel);
        final nextHeading = find.text(l10n.userSettingsPreferences);
        final button = find.widgetWithText(OutlinedButton, l10n.themeTitle);

        expect(heading, findsOneWidget);
        expect(nextHeading, findsOneWidget);
        expect(button, findsOneWidget);

        final headingY = tester.getTopLeft(heading).dy;
        final nextY = tester.getTopLeft(nextHeading).dy;
        final buttonY = tester.getTopLeft(button).dy;
        expect(
          buttonY,
          inInclusiveRange(headingY, nextY),
          reason: 'the Theme control belongs to the Appearance section',
        );

        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.text('theme screen'), findsOneWidget);
      },
    );
  });

  group('user_settings_close_button_test.dart', () {
    // The settings screen's close button used to carry only a Tooltip ("Close")
    // with no real Semantics label — invisible to `find.bySemanticsLabel` and
    // unreachable by accessibility tooling. This test pins the fix: the button
    // must be findable by its semantic label and activatable.
    late MockMatrixBackend mock;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      mock = MockMatrixBackend();
      mock.fakeLogin('alice', 'https://example.org');
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) async => <Map<String, String>>[]);
      BareChatBackend.injectTestBackend(mock);
    });

    tearDown(BareChatBackend.resetBackend);

    Future<void> _drain(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('close button is findable by semantic label and activatable', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCUserSettings(),
        ),
      );
      await _drain(tester);

      // The close button must be findable by its semantic label — this is the
      // exact lookup that failed before the fix (tooltipOnly=true meant the
      // label lived on the Tooltip, not on a Semantics node).
      final closeButton = find.bySemanticsLabel('Close');
      expect(closeButton, findsOneWidget);

      // Activating it must not throw — the button is wired to maybePop, which
      // is a no-op at the root but must still be reachable and tappable.
      await tester.tap(closeButton);
      await _drain(tester);

      expect(tester.takeException(), isNull);
      expect(find.byType(BCUserSettings), findsOneWidget);
    });
  });

  group('user_settings_display_name_validation_test.dart', () {
    // REQ-MISC-024/030: a display-name field that has no real error must stay
    // neutral on both light and dark themes. The audit finding was a field painted
    // in the error colour while the request to the homeserver had merely reported
    // "no display name set" (M_NOT_FOUND), not a fetch failure.
    late MockMatrixBackend mock;

    setUp(() async {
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

    Future<void> pumpSettings(WidgetTester tester, ThemeData theme) async {
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          darkTheme: theme,
          themeMode: ThemeMode.light,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCUserSettings(),
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final entry in <Map<String, Object>>[
      {'label': 'light', 'theme': ThemeData.light()},
      {'label': 'dark', 'theme': ThemeData.dark()},
    ]) {
      testWidgets(
        'REQ-MISC-024-calm: neutral display-name field on ${entry['label']} theme',
        (tester) async {
          when(() => mock.getOwnDisplayName()).thenAnswer((_) async => '');
          await pumpSettings(tester, entry['theme'] as ThemeData);

          expect(
            find.byIcon(Icons.error_outline),
            findsNothing,
            reason: 'calm field must not carry the error icon',
          );
        },
      );
    }

    testWidgets('REQ-MISC-024-error: a genuine fetch failure is still red', (
      tester,
    ) async {
      when(
        () => mock.getOwnDisplayName(),
      ).thenThrow(Exception('getOwnDisplayName failed: [500] boom'));
      await pumpSettings(tester, ThemeData.light());

      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });
  });

  group('user_settings_session_panel_semantics_test.dart', () {
    // The settings screen's session panel (caption, server, sync status, sync
    // policy) is one status panel. As four separate sibling text nodes it read as
    // four lines of restating copy and was four screen-reader stops; it must be
    // ONE semantics node carrying all four facts.
    late MockMatrixBackend mock;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      mock = MockMatrixBackend();
      mock.fakeLogin('alice', 'https://example.org');
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice A');
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) async => <Map<String, String>>[]);
      BareChatBackend.injectTestBackend(mock);
    });

    tearDown(BareChatBackend.resetBackend);

    testWidgets('session caption, server, sync status and sync policy are one '
        'semantics node', (tester) async {
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCUserSettings(),
        ),
      );
      await tester.pumpAndSettle();

      final l10n = L10nEn();
      final caption = tester.getSemantics(
        find.text(l10n.userSettingsSessionLabel),
      );
      final policy = tester.getSemantics(
        find.text(l10n.userSettingsSyncAutomaticExplanation),
      );
      final server = tester.getSemantics(
        find.textContaining(l10n.userSettingsServerLabel('').trim()),
      );
      expect(
        caption.id,
        policy.id,
        reason: 'caption and policy: separate nodes',
      );
      expect(
        caption.id,
        server.id,
        reason: 'caption and server: separate nodes',
      );
      final label = caption.getSemanticsData().label;
      expect(label, contains(l10n.userSettingsSessionLabel));
      expect(label, contains(l10n.userSettingsSyncAutomaticExplanation));
      expect(
        label,
        contains(
          l10n.userSettingsSyncStatusLabel('').replaceAll(':', '').trim(),
        ),
      );
      handle.dispose();
    });
  });

  group('user_settings_story_button_ru_lines_test.dart', () {
    // At 400 px in Russian the settings button "Кто может
    // просматривать мою историю" wrapped to three lines. It must take at most two.
    // Line count is measured against the label's own line height (a single-line
    // sibling button label), so the Ahem test font does not matter.
    testWidgets('ru story-viewers button label is at most 2 lines at 400 px', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final mock = MockMatrixBackend();
      mock.fakeLogin('alice', 'https://example.org');
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice A');
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) async => <Map<String, String>>[]);
      BareChatBackend.injectTestBackend(mock);
      addTearDown(BareChatBackend.resetBackend);

      tester.view.physicalSize = const Size(400, 6000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCUserSettings(),
        ),
      );
      await tester.pumpAndSettle();

      final ru = L10nRu();
      final story = find.text(ru.whoCanViewMyStory);
      final ref = find.text(ru.downloads);
      expect(story, findsOneWidget);
      expect(ref, findsOneWidget);
      final oneLine = tester.getSize(ref).height;
      final lines = (tester.getSize(story).height / oneLine).round();
      expect(
        lines,
        lessThanOrEqualTo(2),
        reason: 'label wrapped to $lines lines',
      );
    });
  });

  group('user_settings_sync_status_honest_test.dart', () {
    // Loaded-but-not-synced must not read as "ready".
    late MockMatrixBackend mock;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      mock = MockMatrixBackend();
      mock.fakeLogin('alice', 'https://example.org');
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) async => <Map<String, String>>[]);
      BareChatBackend.injectTestBackend(mock);
    });

    tearDown(BareChatBackend.resetBackend);

    Future<void> drain(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('loaded but not synced is not ready', (tester) async {
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCUserSettings(),
        ),
      );
      await drain(tester);

      expect(find.text('Ready'), findsNothing);
    });
  });
}
