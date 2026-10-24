// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-003 (issue #58): "Scroll through a list in both light and dark
// themes... confirm the scrollbar color/style is appropriate for each theme,
// not a hardcoded default."
//
// The scrollbar itself is painted entirely by Flutter (ScrollbarThemeData),
// not handed off to any platform/OS chrome, so — unlike a system nav/status
// bar color — whether it actually derives from the active ColorScheme is
// directly observable in a widget test. Uses the same `FluffyThemes
// .buildTheme` harness technique as test/barechat/transparent_navbar_theme_
// test.dart and theme_font_test.dart.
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

  Color resolveThumb(ThemeData theme) =>
      theme.scrollbarTheme.thumbColor!.resolve(<WidgetState>{})!;

  // covers: REQ-THEME-003
  testWidgets(
    'the scrollbar thumb/track colors derive from the active ColorScheme, '
    'not a hardcoded default',
    (tester) async {
      final theme = await buildThemeIn(tester, Brightness.light);
      final scrollbar = theme.scrollbarTheme;
      expect(
        resolveThumb(theme),
        theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
        reason:
            'the resting thumb color must track the theme\'s onSurfaceVariant, not '
            'Scrollbar\'s own hardcoded default',
      );
      expect(
        scrollbar.trackColor!.resolve(<WidgetState>{}),
        theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
      );
    },
  );

  // covers: REQ-THEME-003
  testWidgets(
    'light and dark themes produce genuinely different scrollbar colors, '
    'each appropriate for its own ColorScheme',
    (tester) async {
      final light = await buildThemeIn(tester, Brightness.light);
      final dark = await buildThemeIn(tester, Brightness.dark);

      expect(
        resolveThumb(light),
        isNot(resolveThumb(dark)),
        reason:
            'a scrollbar that looks the same in light and dark would mean it fell back '
            'to a hardcoded default instead of the active theme',
      );
      // Each theme's scrollbar must still match ITS OWN colorScheme, not
      // just differ from the other for an unrelated reason.
      expect(
        resolveThumb(light),
        light.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
      );
      expect(
        resolveThumb(dark),
        dark.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
      );
    },
  );
}
