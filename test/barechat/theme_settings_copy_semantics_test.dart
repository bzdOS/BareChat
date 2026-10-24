// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// UX cleanup on lib/barechat/ui/theme_settings.dart, following the same
// house style as test/barechat/login_intro_copy_test.dart. A device
// accessibility-tree pass on the Android test device (Android 16) found the app-bar
// "Reset theme" button exposing two accessibility nodes with identical
// bounds ("Reset theme" + "Restore default theme") — a Tooltip restating its
// child's visible label in different words — and five appearance-block
// sentences that had accumulated into near-duplicate restatements.
//
// Unlike user_settings.dart, BCThemeSettings can be pumped directly (see
// test/barechat/dark_theme_variants_test.dart), so this drives the real,
// unmodified production widget rather than a harness reproduction.
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpThemeSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: ThemeBuilder(
          builder: (context, themeMode, primaryColor) =>
              const BCThemeSettings(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('TASK 2: "Reset theme" no longer carries a restating tooltip', () {
    testWidgets('label renders, and the old restating tooltip is gone', (
      tester,
    ) async {
      await pumpThemeSettings(tester);

      expect(find.text('Reset theme'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('Reset theme'),
          matching: find.byType(Tooltip),
        ),
        findsNothing,
        reason:
            'Restore default theme merely restated "Reset theme" in '
            'different words — a second, synonymous accessible name for the '
            'same button (device accessibility-tree pass on the Android test device)',
      );
      expect(find.byTooltip('Restore default theme'), findsNothing);
    });
  });

  group('OLED switch subtitle no longer leaks an upstream issue number', () {
    testWidgets('subtitle is the real description, not "FC #2766"', (
      tester,
    ) async {
      await pumpThemeSettings(tester);

      expect(
        find.text('FC #2766'),
        findsNothing,
        reason:
            'The OLED dark switch subtitle was a hardcoded, '
            'unlocalized upstream FluffyChat issue number rendered '
            'verbatim to the user (seen in a screenshot of the release '
            'Windows build) instead of a real description.',
      );
      expect(find.text('True black background'), findsOneWidget);
    });
  });

  group('TASK 3: appearance-block copy consolidation preserves every fact', () {
    testWidgets('consolidated copy renders, redundant restatements are gone', (
      tester,
    ) async {
      await pumpThemeSettings(tester);

      expect(
        find.text(
          'System follows your OS; changes apply instantly across every page.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Dark mode uses less light and saves battery.'),
        findsOneWidget,
      );

      expect(find.text('System theme follows your OS.'), findsNothing);
      expect(
        find.text('Changes apply instantly across the app.'),
        findsNothing,
      );
      expect(find.text('Theme applies to all pages.'), findsNothing);
      expect(find.text('Dark mode uses less light.'), findsNothing);
      expect(find.text('Dark mode saves battery.'), findsNothing);
    });
  });
}
