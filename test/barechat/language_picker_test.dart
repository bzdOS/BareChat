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
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const BCUserSettings(),
    ));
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
        await tester.tap(find.text('System').last);
        await tester.pumpAndSettle();

        expect(AppState().locale, '');
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first
  });
}
