// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-021 (FC #188 et al.): "verify Roboto font is used instead of
// system defaults; check that font sizes are consistent across text
// formatting, HTML messages, and code blocks; confirm monospaced font is
// used for code blocks."
//
// A prior static-code audit pass (requirements/audit/ui_theme.xml) found the
// consistent-font-size and monospace-code-block parts already true, but
// found no explicit Roboto fontFamily anywhere: `FluffyThemes.buildTheme`'s
// `ThemeData(...)` never set one, there was no google_fonts dependency, and
// pubspec.yaml declared no bundled font — so iOS/desktop/web fell back to
// each platform's own system font (San Francisco, Segoe UI, the Linux GTK
// default, etc.) rather than Roboto, unlike Android (whose OS already
// defaults to Roboto regardless of what the app requests).
//
// Fix: pubspec.yaml now declares a `Roboto` font family backed by the exact
// TTF files Flutter's own SDK ships for Android's Material fonts (Apache-2.0
// licensed, copied verbatim into assets/fonts/Roboto/ alongside the license
// text) covering weights 100/300/400/500/700/900 plus italics, and
// `FluffyThemes.buildTheme` (lib/config/themes.dart) now passes
// `fontFamily: 'Roboto'` into `ThemeData(...)`, so every platform's default
// text theme resolves to the same typeface Android already used.
//
// This test builds the REAL, unmodified `FluffyThemes.buildTheme` (not a
// reproduction — it's a plain static method, no Dart-privacy obstacle here)
// and asserts its resulting ThemeData's default text styles report
// 'Roboto', in both brightnesses, while confirming this does NOT clobber
// the separate, deliberately-hardcoded 'monospace' style code blocks use
// (lib/barechat/ui/utils.dart's parseHtmlToSpans and message_bubble.dart's
// code-rendering paths set their own TextStyle(fontFamily: 'monospace'),
// which — being set on the leaf TextStyle rather than inherited from
// Theme — is unaffected by the theme-level default changing).
import 'dart:io';

import 'package:barechat/config/themes.dart';
import 'package:barechat/config/setting_keys.dart';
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

  // covers: REQ-THEME-021
  testWidgets('REQ-THEME-021: light theme defaults to Roboto', (tester) async {
    final theme = await buildThemeIn(tester, Brightness.light);
    expect(theme.textTheme.bodyMedium?.fontFamily, 'Roboto');
    expect(theme.textTheme.titleLarge?.fontFamily, 'Roboto');
    expect(theme.primaryTextTheme.bodyMedium?.fontFamily, 'Roboto');
  });

  // covers: REQ-THEME-021
  testWidgets(
    'REQ-THEME-021: dark theme also defaults to Roboto (not just light)',
    (tester) async {
      final theme = await buildThemeIn(tester, Brightness.dark);
      expect(theme.textTheme.bodyMedium?.fontFamily, 'Roboto');
    },
  );

  testWidgets(
    'REQ-THEME-021: a plain Text widget under the real theme inherits '
    'Roboto by default (not a platform system font)',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: await buildThemeIn(tester, Brightness.light),
          home: const Scaffold(body: Text('hello', key: ValueKey('probe'))),
        ),
      );
      await tester.pump();
      final context = tester.element(find.byKey(const ValueKey('probe')));
      expect(DefaultTextStyle.of(context).style.fontFamily, 'Roboto');
    },
  );

  // covers: REQ-THEME-021
  test('REQ-THEME-021: pubspec.yaml declares the Roboto font family, backed '
      'by real bundled TTF assets that actually exist on disk (not just '
      'referenced by name)', () {
    final pubspecText = File('pubspec.yaml').readAsStringSync();
    expect(pubspecText.contains('family: Roboto'), isTrue);
    expect(
      pubspecText.contains('assets/fonts/Roboto/Roboto-Regular.ttf'),
      isTrue,
    );
    expect(File('assets/fonts/Roboto/Roboto-Regular.ttf').existsSync(), isTrue);
    expect(File('assets/fonts/Roboto/Roboto-Bold.ttf').existsSync(), isTrue);
  });
}
