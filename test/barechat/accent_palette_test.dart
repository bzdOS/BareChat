// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// covers: REQ-THEME-041
//
// The accent the user chose reaches the theme and stays readable.

import 'package:barechat/barechat/features/accent_palette.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/config/themes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const presets = BCTokens.light;
  final accents = [
    presets.accentPurple,
    presets.accentBlue,
    presets.accentTeal,
    presets.accentGreen,
    presets.accentOrange,
    presets.accentRed,
    presets.accentPink,
    presets.accentIndigo,
    presets.accentCyan,
    presets.accentAmber,
    const Color(0xFFFFFFFF),
    const Color(0xFF000000),
  ];

  test('without a choice the palette is the design one', () {
    expect(
      accentedPalette(BCTokens.light, null, Brightness.light),
      same(BCTokens.light),
    );
  });

  test('every accent reads in both themes', () {
    for (final b in Brightness.values) {
      final base = b == Brightness.dark ? BCTokens.dark : BCTokens.light;
      for (final accent in accents) {
        final p = accentedPalette(base, accent, b);
        final why = '$accent ${b.name}';
        for (final ground in [p.sur, p.bg]) {
          expect(contrastRatio(p.acc, ground), greaterThan(4.49), reason: why);
        }
        expect(contrastRatio(p.accInk, p.acc), greaterThan(4.49), reason: why);
        expect(
          contrastRatio(p.acc2, p.accSoft),
          greaterThan(4.49),
          reason: why,
        );
      }
    }
  });

  testWidgets('the theme carries the chosen accent', (tester) async {
    for (final b in Brightness.values) {
      late ThemeData theme;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              theme = FluffyThemes.buildTheme(context, b, presets.accentPurple);
              return const SizedBox();
            },
          ),
        ),
      );
      final base = b == Brightness.dark ? BCTokens.dark : BCTokens.light;
      final want = accentedPalette(base, presets.accentPurple, b);
      expect(theme.colorScheme.primary, want.acc);
      expect(theme.colorScheme.primaryContainer, want.accSoft);
      expect(theme.extension<BCPalette>(), want);
      expect(theme.chipTheme.selectedColor, want.accSoft);
      expect(theme.chipTheme.iconTheme!.color, want.acc);
    }
  });
}
