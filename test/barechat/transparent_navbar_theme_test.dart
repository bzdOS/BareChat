// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-028 (issue #56): "App supports transparent navigation bar
// display as a UI variant" — verify the "Transparent navigation bar
// (Android)" setting (requirements/settings.xml, key `transparentNavBar`)
// actually changes what `FluffyThemes.buildTheme` (lib/config/themes.dart)
// produces, in both brightnesses, and that it's off by default.
//
// This is new coverage, not a fix: reading the code confirmed
// `AppState().boolOf(SettingKeys.transparentNavBar)` (themes.dart:60) already gates
// `systemNavigationBarColor`/`systemNavigationBarContrastEnforced` inside the
// AppBarTheme's `systemOverlayStyle` (themes.dart:128-139) correctly, but no
// test exercised it before this pass — this closes that gap using the same
// `FluffyThemes.buildTheme` harness technique test/barechat/theme_font_test
// .dart already established (a plain static method, no Dart-privacy
// obstacle).
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/config/themes.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

  SystemUiOverlayStyle overlayStyleOf(ThemeData theme) =>
      theme.appBarTheme.systemOverlayStyle!;

  // covers: REQ-THEME-028
  testWidgets('REQ-THEME-028: defaults to an opaque nav bar matching the '
      'surface color, with contrast enforcement on', (tester) async {
    final theme = await buildThemeIn(tester, Brightness.light);
    final style = overlayStyleOf(theme);
    expect(style.systemNavigationBarColor, theme.colorScheme.surface);
    expect(style.systemNavigationBarContrastEnforced, isTrue);
  });

  // covers: REQ-THEME-028
  testWidgets('REQ-THEME-028: turning on "transparentNavBar" makes the light '
      'theme\'s nav bar transparent and disables contrast enforcement', (
    tester,
  ) async {
    await AppState().setBool(SettingKeys.transparentNavBar, true);
    addTearDown(() => AppState().setBool(SettingKeys.transparentNavBar, false));

    final theme = await buildThemeIn(tester, Brightness.light);
    final style = overlayStyleOf(theme);
    expect(style.systemNavigationBarColor, Colors.transparent);
    expect(style.systemNavigationBarContrastEnforced, isFalse);
  });

  // covers: REQ-THEME-028
  testWidgets('REQ-THEME-028: the dark theme respects the same setting, '
      'independently of brightness', (tester) async {
    await AppState().setBool(SettingKeys.transparentNavBar, true);
    addTearDown(() => AppState().setBool(SettingKeys.transparentNavBar, false));

    final theme = await buildThemeIn(tester, Brightness.dark);
    final style = overlayStyleOf(theme);
    expect(style.systemNavigationBarColor, Colors.transparent);
    expect(style.systemNavigationBarContrastEnforced, isFalse);
  });

  // covers: REQ-THEME-028
  testWidgets('REQ-THEME-028: turning the setting back off restores the '
      'opaque nav bar (round-trips, not a one-way switch)', (tester) async {
    await AppState().setBool(SettingKeys.transparentNavBar, true);
    await AppState().setBool(SettingKeys.transparentNavBar, false);

    final theme = await buildThemeIn(tester, Brightness.light);
    final style = overlayStyleOf(theme);
    expect(style.systemNavigationBarColor, theme.colorScheme.surface);
    expect(style.systemNavigationBarContrastEnforced, isTrue);
  });
}
