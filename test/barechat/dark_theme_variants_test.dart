// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-005: "Choose from multiple dark theme variants, including a dark
// gray option alongside pure black."
//
// The settings page offers two distinct dark-theme paths:
//  1. "Dark" — the default Material 3 dark-gray tonal surface
//  2. "OLED dark (pure black)" — an override that sets scaffold/card
//     backgrounds to pure black for OLED power savings.
//
// This test mounts the real BCThemeSettings page (via its DI seam) and
// asserts both controls are present and functional, proving a user can
// reach and toggle each dark variant.

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppState().init();
  });

  // covers: REQ-THEME-005
  testWidgets(
    'REQ-THEME-005: settings page exposes both Dark and OLED dark options',
    (tester) async {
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

      // The "Dark" theme-mode option is present.
      expect(find.text('Dark'), findsOneWidget);
      expect(find.text('Always dark theme'), findsOneWidget);

      // The "OLED dark (pure black)" toggle is present.
      expect(find.text('OLED dark (pure black)'), findsOneWidget);
      expect(
        find.text('Uses pure black to save battery on OLED screens.'),
        findsOneWidget,
      );
    },
  );

  // covers: REQ-THEME-005
  testWidgets('REQ-THEME-005: toggling OLED dark persists the setting', (
    tester,
  ) async {
    // Use a tall viewport so all settings (including the OLED toggle lower
    // in the list) are rendered and reachable.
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

    // OLED toggle should start off.
    final oledText = find.text('OLED dark (pure black)');
    expect(oledText, findsOneWidget);

    // Find the nearest SwitchListTile ancestor.
    final switchTile = find.ancestor(
      of: oledText,
      matching: find.byType(SwitchListTile),
    );
    expect(switchTile, findsOneWidget);
    final switchWidget = tester.widget<SwitchListTile>(switchTile);
    expect(switchWidget.value, isFalse);

    // Tap to enable.
    await tester.tap(switchTile);
    await tester.pumpAndSettle();

    // Verify persisted.
    expect(AppState().boolOf(SettingKeys.oledMode), isTrue);
  });

  // covers: REQ-THEME-020 C2, C4
  testWidgets(
    'switching theme mode repeatedly (dark -> light -> dark) rebuilds cleanly, '
    'each switch taking effect, with no crash and no rendering error',
    (tester) async {
      late ThemeMode current;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: ThemeBuilder(
            builder: (context, themeMode, primaryColor) {
              current = themeMode;
              return Scaffold(body: Text('mode: ${themeMode.name}'));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final controller = ThemeController.of(
        tester.element(find.byType(Scaffold)),
      );

      for (final mode in [ThemeMode.dark, ThemeMode.light, ThemeMode.dark]) {
        await controller.setThemeMode(mode);
        await tester.pumpAndSettle();
        expect(
          current,
          mode,
          reason:
              'the builder must rebuild with the newly selected theme mode, not a stale one',
        );
        expect(find.text('mode: ${mode.name}'), findsOneWidget);
        expect(
          tester.takeException(),
          isNull,
          reason:
              'switching theme mode must never throw or leave a rendering error behind',
        );
      }
    },
  );
}
