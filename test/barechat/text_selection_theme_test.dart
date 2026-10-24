// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-024 (issues #503, #578, #3044): "...Check theme-aware text
// interaction prompts display with foreground and background colors that
// match the current theme."
//
// The text-selection handle/highlight is painted by Flutter's own
// TextSelectionThemeData, not handed off to any platform chrome, so whether
// it actually derives from the active ColorScheme (rather than Flutter's
// hardcoded default) is directly observable in a widget test. Uses the same
// `FluffyThemes.buildTheme` harness technique as
// test/barechat/transparent_navbar_theme_test.dart and scrollbar_theme_test
// .dart.
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/config/themes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  Future<ThemeData> buildThemeIn(
    WidgetTester tester,
    Brightness brightness,
  ) async {
    ThemeData? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            result = FluffyThemes.buildTheme(context, brightness);
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pump();
    return result!;
  }

  // covers: REQ-THEME-024 C2
  testWidgets(
    'the text-selection highlight and handle colors derive from the active '
    'ColorScheme in both brightnesses, not a hardcoded default',
    (tester) async {
      final light = await buildThemeIn(tester, Brightness.light);
      final dark = await buildThemeIn(tester, Brightness.dark);

      for (final theme in [light, dark]) {
        expect(
          theme.textSelectionTheme.selectionColor,
          theme.colorScheme.onSurface.withAlpha(128),
        );
        expect(
          theme.textSelectionTheme.selectionHandleColor,
          theme.colorScheme.secondary,
        );
      }
      expect(
        light.textSelectionTheme.selectionHandleColor,
        isNot(dark.textSelectionTheme.selectionHandleColor),
        reason:
            'a selection handle that looks the same in light and dark would mean it '
            'fell back to a hardcoded default instead of the active theme',
      );
    },
  );
}
