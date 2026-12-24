// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// covers: REQ-THEME-041
//
// The app theme comes from the generated design tokens (schema/
// design_tokens.xml, design system 0.9) and the fonts are bundled.

import 'dart:io';

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/config/themes.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';
// ignore: depend_on_referenced_packages
import 'package:yaml/yaml.dart';

Future<ThemeData> _buildIn(WidgetTester tester, Brightness brightness) async {
  late ThemeData theme;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          theme = FluffyThemes.buildTheme(context, brightness);
          return const SizedBox();
        },
      ),
    ),
  );
  return theme;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final brightness in Brightness.values) {
    final palette = brightness == Brightness.dark
        ? BCTokens.dark
        : BCTokens.light;
    testWidgets('buildTheme(${brightness.name}) takes colours and fonts '
        'from the tokens', (tester) async {
      final theme = await _buildIn(tester, brightness);
      expect(theme.colorScheme.primary, palette.acc);
      expect(theme.colorScheme.onPrimary, palette.accInk);
      expect(theme.colorScheme.surface, palette.sur);
      expect(theme.colorScheme.error, palette.red);
      expect(theme.colorScheme.scrim, palette.scrim);
      expect(
        theme.scaffoldBackgroundColor,
        brightness == Brightness.dark ? palette.bg : palette.sur,
      );
      expect(theme.textTheme.bodyMedium!.fontFamily, 'Inter');
      expect(theme.textTheme.bodyMedium!.fontSize, 13);
      expect(theme.extension<BCPalette>(), palette);
    });
  }

  test('generated tokens equal the data file schema/design_tokens.xml', () {
    final doc = XmlDocument.parse(
      File('schema/design_tokens.xml').readAsStringSync(),
    );
    Color parse(String v) {
      if (v.startsWith('#')) {
        final rgb = int.parse(v.substring(1), radix: 16);
        return Color.fromARGB(
          255,
          (rgb >> 16) & 255,
          (rgb >> 8) & 255,
          rgb & 255,
        );
      }
      final m = RegExp(r'rgba\((\d+),(\d+),(\d+),([0-9.]+)\)').firstMatch(v)!;
      return Color.fromRGBO(
        int.parse(m[1]!),
        int.parse(m[2]!),
        int.parse(m[3]!),
        double.parse(m[4]!),
      );
    }

    final colors = doc.findAllElements('color').toList();
    expect(colors.length, 40);
    // Read each field of the palette by name through its copyWith-free
    // string form: compare the whole palette built from the file.
    BCPalette fromFile(String attr) {
      Color c(String id) => parse(
        colors
            .firstWhere((e) => e.getAttribute('id') == id)
            .getAttribute(attr)!,
      );
      return BCPalette(
        bg: c('bg'),
        bg1: c('bg1'),
        sur: c('sur'),
        sur2: c('sur2'),
        bd: c('bd'),
        bd2: c('bd2'),
        ink: c('ink'),
        ink2: c('ink2'),
        ink3: c('ink3'),
        acc: c('acc'),
        acc2: c('acc2'),
        accSoft: c('accSoft'),
        accInk: c('accInk'),
        blue: c('blue'),
        blueSoft: c('blueSoft'),
        amber: c('amber'),
        amberHi: c('amberHi'),
        amberSoft: c('amberSoft'),
        violet: c('violet'),
        violetSoft: c('violetSoft'),
        red: c('red'),
        redSoft: c('redSoft'),
        slate: c('slate'),
        slateSoft: c('slateSoft'),
        accentPurple: c('accentPurple'),
        accentBlue: c('accentBlue'),
        accentTeal: c('accentTeal'),
        accentGreen: c('accentGreen'),
        accentOrange: c('accentOrange'),
        accentRed: c('accentRed'),
        accentPink: c('accentPink'),
        accentIndigo: c('accentIndigo'),
        accentCyan: c('accentCyan'),
        accentAmber: c('accentAmber'),
        oledBg1: c('oledBg1'),
        oledBg2: c('oledBg2'),
        oledBg3: c('oledBg3'),
        oledBg4: c('oledBg4'),
        scrim: c('scrim'),
        transparent: c('transparent'),
      );
    }

    expect(BCTokens.light, fromFile('light'));
    expect(BCTokens.dark, fromFile('dark'));
  });

  testWidgets('the seed argument no longer decides colours', (tester) async {
    late ThemeData seeded;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            seeded = FluffyThemes.buildTheme(
              context,
              Brightness.light,
              BCTokens.light.accentPink,
            );
            return const SizedBox();
          },
        ),
      ),
    );
    expect(seeded.colorScheme.primary, BCTokens.light.acc);
  });

  testWidgets('BCPalette is registered on the theme and found by of()', (
    tester,
  ) async {
    late ThemeData theme;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            theme = FluffyThemes.buildTheme(context, Brightness.dark);
            return const SizedBox();
          },
        ),
      ),
    );
    BCPalette? found;
    BCPalette? viaTheme;
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Builder(
          builder: (context) {
            found = BCPalette.of(context);
            viaTheme = Theme.of(context).extension<BCPalette>();
            return const SizedBox();
          },
        ),
      ),
    );
    // MaterialApp animates a changed theme; let the new one settle.
    await tester.pumpAndSettle();
    expect(viaTheme, isNotNull);
    expect(found!.acc, BCTokens.dark.acc);
  });

  test('BCPalette.lerp returns the ends and copyWith changes one field', () {
    const a = BCTokens.light;
    const b = BCTokens.dark;
    expect(a.lerp(b, 0), a);
    expect(a.lerp(b, 1), b);
    final mid = a.lerp(b, 0.5);
    expect(mid.acc, isNot(a.acc));
    expect(mid.acc, isNot(b.acc));
    final changed = a.copyWith(acc: b.acc);
    expect(changed.acc, b.acc);
    expect(changed.bg, a.bg);
  });

  test(
    'every bundled font asset declared in pubspec.yaml exists and loads',
    () async {
      final pubspec =
          loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
      final families = (pubspec['flutter'] as YamlMap)['fonts'] as YamlList;
      final wanted = {'Inter', 'JetBrains Mono', 'Unbounded'};
      final seen = <String>{};
      for (final family in families) {
        final name = family['family'] as String;
        if (!wanted.contains(name)) continue;
        seen.add(name);
        final faces = family['fonts'] as YamlList;
        expect(faces, isNotEmpty, reason: name);
        final loader = FontLoader(name);
        for (final face in faces) {
          final path = face['asset'] as String;
          expect(File(path).existsSync(), isTrue, reason: path);
          loader.addFont(rootBundle.load(path));
        }
        await loader.load();
      }
      expect(seen, wanted);
    },
  );
}
