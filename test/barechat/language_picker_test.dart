// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for the "Language" dropdown in BCUserSettings (REQ-L10N-001):
// it used to hardcode only System/English/Russian even though BareChat ships
// translations for 58 locales (lib/l10n/*.arb, L10n.supportedLocales). This
// locks down that every supported locale is now selectable in-app, labeled
// with its own native name, and that picking one persists an AppState code
// that `localeFromStoredCode` (fluffy_chat_app.dart's locale resolution)
// parses back into a real Locale — including a country-variant code
// (pt_BR), the specific case the old single-arg `Locale(appState.locale)`
// call silently mishandled.
import 'dart:io';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/locale_resolution.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/widgets/locale_review_badge.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
  final soAvailable = File(soPath).existsSync();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init(dbPath: null);
    await AppState().setLocale(''); // start each test on "System"
  });

  tearDown(() async {
    await AppState().setLocale('');
  });

  Future<void> pump(WidgetTester tester) async {
    // Same tall viewport as custom_profile_fields_test.dart: the Language
    // row sits well past the default 800x600 test viewport.
    tester.view.physicalSize = const Size(800, 2400);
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
    await tester.pumpAndSettle();
  }

  // covers: REQ-L10N-001
  group('REQ-L10N-001: Language dropdown offers every supported locale', () {
    testWidgets(
      'the dropdown has one item per L10n.supportedLocales entry plus System',
      (tester) async {
        await pump(tester);

        await tester.tap(find.byType(DropdownButton<String>));
        await tester.pumpAndSettle();

        // Each supported locale must be reachable by its own native name —
        // spot-check a handful spanning scripts/variants, not just the
        // Latin-alphabet ones the old 3-item list already covered. The
        // dropdown's popup menu only *builds* items near the current
        // scroll position (it's backed by a Sliver, not an eagerly-built
        // list) — scrollUntilVisible drags it open exactly like a real user
        // would to reach entries further down, rather than assuming
        // everything is already in the tree.
        for (final expected in [
          'System',
          'English',
          'Русский',
          'العربية', // ar — near the top
          'עברית', // he — REQ-L10N-002's missing in-app entry, mid-list
          'Português (Brasil)', // pt_BR — a country-variant code, further down
          '中文（繁體）', // zh_Hant — a script-variant code, the very last entry
        ]) {
          // 'System' (the initially-selected value) is already rendered
          // twice — once in the closed button, once in the open list —
          // which trips scrollUntilVisible's "expects exactly one match"
          // internals; only scroll for entries not already present.
          if (find.text(expected).evaluate().isEmpty) {
            await tester.scrollUntilVisible(
              find.text(expected),
              200,
              scrollable: find.byType(Scrollable).last,
            );
          }
          expect(
            find.text(expected).evaluate().isNotEmpty,
            true,
            reason: 'expected a "$expected" item in the language dropdown',
          );
        }
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    testWidgets(
      'selecting a plain-language-code locale (Arabic) persists a code '
      "localeFromStoredCode resolves back to that Locale",
      (tester) async {
        await pump(tester);

        await tester.tap(find.byType(DropdownButton<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('العربية').last);
        await tester.pumpAndSettle();

        expect(AppState().locale, 'ar');
        expect(
          localeFromStoredCode(AppState().locale, L10n.supportedLocales),
          const Locale('ar'),
        );
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    testWidgets(
      'selecting a country-variant locale (pt_BR) persists a code that '
      'resolves to Locale("pt", "BR"), not a mangled languageCode',
      (tester) async {
        await pump(tester);

        await tester.tap(find.byType(DropdownButton<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Português (Brasil)').last);
        await tester.pumpAndSettle();

        expect(AppState().locale, 'pt_BR');
        final resolved = localeFromStoredCode(
          AppState().locale,
          L10n.supportedLocales,
        );
        expect(resolved, const Locale('pt', 'BR'));
        expect(resolved, isNot(const Locale('pt_BR')));
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    testWidgets(
      'picking System after choosing a language clears the override back '
      'to empty',
      (tester) async {
        await pump(tester);
        await AppState().setLocale('ru');
        await tester.pumpAndSettle();

        await tester.tap(find.byType(DropdownButton<String>));
        await tester.pumpAndSettle();
        // The menu opens at the chosen language; System is the first entry.
        final system = find.text('System');
        await tester.dragUntilVisible(
          system,
          find.byType(ListView).last,
          const Offset(0, 300),
        );
        await tester.tap(system.last);
        await tester.pumpAndSettle();

        expect(AppState().locale, '');
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first
  });

  // covers: REQ-L10N-005
  group('REQ-L10N-005: unreviewed-translation badge', () {
    Future<void> pumpFullMenu(WidgetTester tester) async {
      // All 57 translated locales must render in this one open menu with
      // nothing culled by virtualization, so the viewport has to be tall
      // enough for the WHOLE popup content, not just the settings page
      // above the button (see pump()'s own tall-viewport comment). The
      // dropdown menu's own overlay is sized against the *screen* height
      // independent of where the button sits in its page's scroll offset,
      // so this is the "enlarge the viewport" fix for the sliver-undercount
      // trap, not the "keep scrolling and hope" one: an item count taken
      // here is a real count, not whatever the first screenful happened to
      // fit. (58 entries * up to ~56px/row for the two-line-tall Row some
      // labels + badge need, comfortably under this.)
      tester.view.physicalSize = const Size(800, 24000);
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
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'all 58 supported locales (English plus the 57 translated ones) '
      'build a LocaleReviewBadge in the same open menu -- not just '
      'however many fit the first screenful -- and exactly 57 of them '
      'render the visible "Unreviewed" tag',
      (tester) async {
        await pumpFullMenu(tester);

        // Every DropdownMenuItem's Wrap includes a LocaleReviewBadge
        // unconditionally -- the widget itself decides internally whether
        // to render the tag or SizedBox.shrink(). So the RIGHT sliver-
        // undercount assertion is against the total locale count
        // (including 'en'), not against "locales minus en": a lower count
        // here means the menu's virtualization culled entries the viewport
        // wasn't tall enough to hold, exactly the trap enlarging the
        // viewport is meant to avoid.
        final totalLocales = L10n.supportedLocales.length;
        expect(
          find.byType(LocaleReviewBadge).evaluate().length,
          totalLocales,
          reason:
              'expected one LocaleReviewBadge widget per supported '
              'locale ($totalLocales total, including en); a lower count '
              "means the menu's virtualization culled some entries instead "
              'of the viewport being tall enough to hold them all',
        );

        // Of those, only the ones NOT overridden in kLocaleReviewStatus
        // (i.e. everything except 'en') should actually show the tag.
        final unreviewedBadgeText = L10n.of(
          tester.element(find.byType(BCUserSettings)),
        ).userSettingsLanguageUnreviewedBadge;
        expect(
          find.text(unreviewedBadgeText).evaluate().length,
          totalLocales - 1,
          reason:
              'expected the visible "Unreviewed" tag on every locale '
              "except the maintainer-reviewed 'en' template",
        );
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    testWidgets(
      'the visible "Unreviewed" tag appears for an unreviewed locale '
      '(Kabyle) and not for the maintainer-reviewed one (English)',
      (tester) async {
        await pumpFullMenu(tester);

        // Kabyle ('kab') carries no override in kLocaleReviewStatus, so it
        // takes the default: unreviewed, badge visible.
        final kabRow = find
            .ancestor(of: find.text('Taqbaylit'), matching: find.byType(Wrap))
            .first;
        expect(
          find.descendant(of: kabRow, matching: find.byType(LocaleReviewBadge)),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: kabRow,
            matching: find.text(
              L10n.of(
                tester.element(kabRow),
              ).userSettingsLanguageUnreviewedBadge,
            ),
          ),
          findsOneWidget,
        );

        // English IS in kLocaleReviewStatus as maintainerReviewed (it is
        // the template every other locale translates from, not itself a
        // translation) -- its row must carry no badge and no "Unreviewed"
        // text at all.
        final enRow = find
            .ancestor(of: find.text('English'), matching: find.byType(Wrap))
            .first;
        expect(
          find.descendant(of: enRow, matching: find.byType(LocaleReviewBadge)),
          findsOneWidget, // the widget is present (SizedBox.shrink build)...
        );
        expect(
          (tester.widget(
                    find.descendant(
                      of: enRow,
                      matching: find.byType(LocaleReviewBadge),
                    ),
                  )
                  as LocaleReviewBadge)
              .locale,
          const Locale('en'),
        );
        expect(
          find.descendant(
            of: enRow,
            matching: find.text(
              L10n.of(
                tester.element(enRow),
              ).userSettingsLanguageUnreviewedBadge,
            ),
          ),
          findsNothing, // ...but it must render nothing for a reviewed locale.
        );
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first
  });
}
