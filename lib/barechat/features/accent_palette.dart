// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/features/accent_palette.dart
// purpose: The design palette with the accent the user chose in place of the
//   design's own.
// intent: any colour may arrive (a preset, a theme file), so the shades are
//   derived from it and pushed until text stays readable in both themes.
// END_AI_HEADER

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/material.dart';

/// WCAG contrast ratio of two opaque colours.
double contrastRatio(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return x > y ? (x + 0.05) / (y + 0.05) : (y + 0.05) / (x + 0.05);
}

// START_CONTRACT: readableOn
// purpose: Move a colour towards [towards] until it reads on every ground.
// input: color; grounds; towards — the ink of the theme.
// output: Color — [color] itself when it already reads.
// END_CONTRACT: readableOn
Color _readableOn(Color color, List<Color> grounds, Color towards) {
  var out = color;
  for (var step = 1; step <= 20; step++) {
    if (grounds.every((g) => contrastRatio(out, g) >= 4.5)) return out;
    out = Color.lerp(color, towards, step / 20)!;
  }
  return out;
}

/// purpose: [base] with [accent] as its accent; [base] itself without one.
BCPalette accentedPalette(BCPalette base, Color? accent, Brightness b) {
  if (accent == null) return base;
  final dark = b == Brightness.dark;
  final chosen = accent.withValues(alpha: 1);
  final acc = _readableOn(chosen, [base.sur, base.bg], base.ink);
  final soft = Color.alphaBlend(
    acc.withValues(alpha: dark ? 0.18 : 0.12),
    base.sur,
  );
  final onAcc = [BCTokens.light.accInk, BCTokens.dark.accInk]
    ..sort((x, y) => contrastRatio(y, acc).compareTo(contrastRatio(x, acc)));
  return base.copyWith(
    acc: acc,
    acc2: _readableOn(Color.lerp(acc, base.ink, 0.15)!, [soft], base.ink),
    accSoft: soft,
    accInk: onAcc.first,
  );
}
