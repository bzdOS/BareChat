// GENERATED — do not edit, run python3 scripts/gen_design_tokens.py
//
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/material.dart';

/// Design tokens, design system 0.9, from schema/design_tokens.xml.
abstract final class BCTokens {
  static const String version = '0.9';

  /// Colours of the light theme.
  static const BCPalette light = BCPalette(
    bg: Color(0xFFF4F3EE),
    bg1: Color(0xFFFBFAF7),
    sur: Color(0xFFFFFFFF),
    sur2: Color(0xFFF1F0EA),
    bd: Color(0xFFE3E1D8),
    bd2: Color(0xFFCFCDC2),
    ink: Color(0xFF20241F),
    ink2: Color(0xFF5A6157),
    ink3: Color(0xFF8A9184),
    acc: Color(0xFF0E7A5C),
    acc2: Color(0xFF0B654C),
    accSoft: Color(0xFFE3F1E9),
    accInk: Color(0xFFFFFFFF),
    blue: Color(0xFF2F6BE4),
    blueSoft: Color(0xFFE4ECFB),
    amber: Color(0xFF9A5B0B),
    amberHi: Color(0xFFD97706),
    amberSoft: Color(0xFFF7EBD9),
    violet: Color(0xFF7A4FD0),
    violetSoft: Color(0xFFECE6F8),
    red: Color(0xFFCE3B31),
    redSoft: Color(0xFFF9E5E2),
    slate: Color(0xFF6E7681),
    slateSoft: Color(0xFFECEDEA),
    accentPurple: Color(0xFF5625BA),
    accentBlue: Color(0xFF1E88E5),
    accentTeal: Color(0xFF00897B),
    accentGreen: Color(0xFF43A047),
    accentOrange: Color(0xFFFB8C00),
    accentRed: Color(0xFFE53935),
    accentPink: Color(0xFFD81B60),
    accentIndigo: Color(0xFF3949AB),
    accentCyan: Color(0xFF00ACC1),
    accentAmber: Color(0xFFFFB300),
    oledBg1: Color(0xFF050505),
    oledBg2: Color(0xFF0A0A0A),
    oledBg3: Color(0xFF0F0F0F),
    oledBg4: Color(0xFF141414),
    shadow: Color(0xFF000000),
    oledBg0: Color(0xFF000000),
    scrim: Color.fromRGBO(24, 28, 24, 0.5),
    transparent: Color.fromRGBO(0, 0, 0, 0.0),
  );

  /// Colours of the dark theme.
  static const BCPalette dark = BCPalette(
    bg: Color(0xFF0F1311),
    bg1: Color(0xFF121714),
    sur: Color(0xFF171D19),
    sur2: Color(0xFF1D2420),
    bd: Color(0xFF262E29),
    bd2: Color(0xFF3A443D),
    ink: Color(0xFFE8ECE6),
    ink2: Color(0xFF9AA69B),
    ink3: Color(0xFF6E7A70),
    acc: Color(0xFF43C68B),
    acc2: Color(0xFF5AD49D),
    accSoft: Color(0xFF16342A),
    accInk: Color(0xFF07130D),
    blue: Color(0xFF7FB0FF),
    blueSoft: Color(0xFF1B2A44),
    amber: Color(0xFFF0B44C),
    amberHi: Color(0xFFF0B44C),
    amberSoft: Color(0xFF3A2E17),
    violet: Color(0xFFB9A0F5),
    violetSoft: Color(0xFF2A2340),
    red: Color(0xFFF08A7E),
    redSoft: Color(0xFF3D211D),
    slate: Color(0xFF97A1A8),
    slateSoft: Color(0xFF242B2E),
    accentPurple: Color(0xFF5625BA),
    accentBlue: Color(0xFF1E88E5),
    accentTeal: Color(0xFF00897B),
    accentGreen: Color(0xFF43A047),
    accentOrange: Color(0xFFFB8C00),
    accentRed: Color(0xFFE53935),
    accentPink: Color(0xFFD81B60),
    accentIndigo: Color(0xFF3949AB),
    accentCyan: Color(0xFF00ACC1),
    accentAmber: Color(0xFFFFB300),
    oledBg1: Color(0xFF050505),
    oledBg2: Color(0xFF0A0A0A),
    oledBg3: Color(0xFF0F0F0F),
    oledBg4: Color(0xFF141414),
    shadow: Color(0xFF000000),
    oledBg0: Color(0xFF000000),
    scrim: Color.fromRGBO(0, 0, 0, 0.66),
    transparent: Color.fromRGBO(0, 0, 0, 0.0),
  );

  static const String fontText = 'Inter';
  static const String fontMono = 'JetBrains Mono';
  static const String fontDisplay = 'Unbounded';

  static const TextStyle display = TextStyle(fontFamily: 'Inter', fontSize: 24.0, fontWeight: FontWeight.w800);
  static const double sizeDisplay = 24.0;
  static const TextStyle headline = TextStyle(fontFamily: 'Inter', fontSize: 21.0, fontWeight: FontWeight.w800);
  static const double sizeHeadline = 21.0;
  static const TextStyle title = TextStyle(fontFamily: 'Inter', fontSize: 16.0, fontWeight: FontWeight.w700);
  static const double sizeTitle = 16.0;
  static const TextStyle itemTitle = TextStyle(fontFamily: 'Inter', fontSize: 13.5, fontWeight: FontWeight.w600);
  static const double sizeItemTitle = 13.5;
  static const TextStyle rowTitleTouch = TextStyle(fontFamily: 'Inter', fontSize: 16.0, fontWeight: FontWeight.w600);
  static const double sizeRowTitleTouch = 16.0;
  static const TextStyle rowPreviewTouch = TextStyle(fontFamily: 'Inter', fontSize: 14.0, fontWeight: FontWeight.w400);
  static const double sizeRowPreviewTouch = 14.0;
  static const TextStyle rowTimeTouch = TextStyle(fontFamily: 'Inter', fontSize: 12.0, fontWeight: FontWeight.w400);
  static const double sizeRowTimeTouch = 12.0;
  static const TextStyle badgeWide = TextStyle(fontFamily: 'Inter', fontSize: 14.0, fontWeight: FontWeight.w600);
  static const double sizeBadgeWide = 14.0;
  static const TextStyle body = TextStyle(fontFamily: 'Inter', fontSize: 13.0, fontWeight: FontWeight.w400);
  static const double sizeBody = 13.0;
  static const TextStyle bodySmall = TextStyle(fontFamily: 'Inter', fontSize: 12.0, fontWeight: FontWeight.w400);
  static const double sizeBodySmall = 12.0;
  static const TextStyle label = TextStyle(fontFamily: 'Inter', fontSize: 12.0, fontWeight: FontWeight.w600);
  static const double sizeLabel = 12.0;
  static const TextStyle caption = TextStyle(fontFamily: 'Inter', fontSize: 10.5, fontWeight: FontWeight.w700, letterSpacing: 1.1);
  static const double sizeCaption = 10.5;
  static const bool captionUppercase = true;
  static const TextStyle meta = TextStyle(fontFamily: 'Inter', fontSize: 11.0, fontWeight: FontWeight.w500, fontFeatures: [FontFeature.tabularFigures()]);
  static const double sizeMeta = 11.0;
  static const TextStyle chip = TextStyle(fontFamily: 'Inter', fontSize: 10.0, fontWeight: FontWeight.w600);
  static const double sizeChip = 10.0;
  static const TextStyle mono = TextStyle(fontFamily: 'JetBrains Mono', fontSize: 12.0, fontWeight: FontWeight.w400);
  static const double sizeMono = 12.0;

  static const double radiusChip = 6.0;
  static const double radiusInput = 10.0;
  static const double radiusButton = 9.0;
  static const double radiusRow = 11.0;
  static const double radiusCard = 14.0;
  static const double radiusBubble = 14.0;
  static const double radiusPill = 999.0;

  static const double space2 = 2.0;
  static const double space4 = 4.0;
  static const double space6 = 6.0;
  static const double space8 = 8.0;
  static const double space10 = 10.0;
  static const double space12 = 12.0;
  static const double space16 = 16.0;

  /// Avatar tints of people and the letter on each.
  static const List<(Color, Color)> huesLight = [
    (Color(0xFFE3EFE7), Color(0xFF3D7A57)),
    (Color(0xFFE4EAF4), Color(0xFF4A6494)),
    (Color(0xFFF1E9DF), Color(0xFF8A6540)),
    (Color(0xFFEBE5F4), Color(0xFF6E5694)),
    (Color(0xFFE0EEF0), Color(0xFF3F7C85)),
    (Color(0xFFF3E4E9), Color(0xFF94566B)),
  ];

  /// Avatar tints of people and the letter on each.
  static const List<(Color, Color)> huesDark = [
    (Color(0xFF1E3328), Color(0xFF7FC79E)),
    (Color(0xFF1E2836), Color(0xFF8FA9D6)),
    (Color(0xFF332A1E), Color(0xFFD0A878)),
    (Color(0xFF2A2338), Color(0xFFB49AD6)),
    (Color(0xFF1B3034), Color(0xFF7FC2CC)),
    (Color(0xFF33222A), Color(0xFFD698AC)),
  ];
}

/// Every colour of the design system for the current brightness.
@immutable
class BCPalette extends ThemeExtension<BCPalette> {
  const BCPalette({
    required this.bg,
    required this.bg1,
    required this.sur,
    required this.sur2,
    required this.bd,
    required this.bd2,
    required this.ink,
    required this.ink2,
    required this.ink3,
    required this.acc,
    required this.acc2,
    required this.accSoft,
    required this.accInk,
    required this.blue,
    required this.blueSoft,
    required this.amber,
    required this.amberHi,
    required this.amberSoft,
    required this.violet,
    required this.violetSoft,
    required this.red,
    required this.redSoft,
    required this.slate,
    required this.slateSoft,
    required this.accentPurple,
    required this.accentBlue,
    required this.accentTeal,
    required this.accentGreen,
    required this.accentOrange,
    required this.accentRed,
    required this.accentPink,
    required this.accentIndigo,
    required this.accentCyan,
    required this.accentAmber,
    required this.oledBg1,
    required this.oledBg2,
    required this.oledBg3,
    required this.oledBg4,
    required this.shadow,
    required this.oledBg0,
    required this.scrim,
    required this.transparent,
  });

  /// app background
  final Color bg;

  /// side columns
  final Color bg1;

  /// cards and bubbles of others
  final Color sur;

  /// inputs and chips
  final Color sur2;

  /// border
  final Color bd;

  /// stronger border
  final Color bd2;

  /// main text
  final Color ink;

  /// secondary text
  final Color ink2;

  /// hints and captions
  final Color ink3;

  /// accent: send button, own bubble tint, unread badges, links
  final Color acc;

  /// accent pressed
  final Color acc2;

  /// accent background
  final Color accSoft;

  /// text on accent
  final Color accInk;

  /// read ticks and info
  final Color blue;

  /// info background
  final Color blueSoft;

  /// relay and warnings
  final Color amber;

  /// relay and warnings, highlighted
  final Color amberHi;

  /// warning background
  final Color amberSoft;

  /// review
  final Color violet;

  /// review background
  final Color violetSoft;

  /// errors, dead end, destructive
  final Color red;

  /// error background
  final Color redSoft;

  /// offline
  final Color slate;

  /// offline background
  final Color slateSoft;

  /// custom accent preset purple
  final Color accentPurple;

  /// custom accent preset blue
  final Color accentBlue;

  /// custom accent preset teal
  final Color accentTeal;

  /// custom accent preset green
  final Color accentGreen;

  /// custom accent preset orange
  final Color accentOrange;

  /// custom accent preset red
  final Color accentRed;

  /// custom accent preset pink
  final Color accentPink;

  /// custom accent preset indigo
  final Color accentIndigo;

  /// custom accent preset cyan
  final Color accentCyan;

  /// custom accent preset amber
  final Color accentAmber;

  /// OLED near-black surface low
  final Color oledBg1;

  /// OLED near-black surface
  final Color oledBg2;

  /// OLED near-black surface high
  final Color oledBg3;

  /// OLED near-black surface highest
  final Color oledBg4;

  /// Colour of drop shadows, before opacity.
  final Color shadow;

  /// Pure black ground of the OLED variant.
  final Color oledBg0;

  /// dimming behind dialogs
  final Color scrim;

  /// fully transparent, for hit targets and invisible fills
  final Color transparent;

  /// The palette of the nearest [Theme]; the light tokens when it has none.
  static BCPalette of(BuildContext context) =>
      Theme.of(context).extension<BCPalette>() ?? BCTokens.light;

  @override
  BCPalette copyWith({
    Color? bg,
    Color? bg1,
    Color? sur,
    Color? sur2,
    Color? bd,
    Color? bd2,
    Color? ink,
    Color? ink2,
    Color? ink3,
    Color? acc,
    Color? acc2,
    Color? accSoft,
    Color? accInk,
    Color? blue,
    Color? blueSoft,
    Color? amber,
    Color? amberHi,
    Color? amberSoft,
    Color? violet,
    Color? violetSoft,
    Color? red,
    Color? redSoft,
    Color? slate,
    Color? slateSoft,
    Color? accentPurple,
    Color? accentBlue,
    Color? accentTeal,
    Color? accentGreen,
    Color? accentOrange,
    Color? accentRed,
    Color? accentPink,
    Color? accentIndigo,
    Color? accentCyan,
    Color? accentAmber,
    Color? oledBg1,
    Color? oledBg2,
    Color? oledBg3,
    Color? oledBg4,
    Color? shadow,
    Color? oledBg0,
    Color? scrim,
    Color? transparent,
  }) => BCPalette(
    bg: bg ?? this.bg,
    bg1: bg1 ?? this.bg1,
    sur: sur ?? this.sur,
    sur2: sur2 ?? this.sur2,
    bd: bd ?? this.bd,
    bd2: bd2 ?? this.bd2,
    ink: ink ?? this.ink,
    ink2: ink2 ?? this.ink2,
    ink3: ink3 ?? this.ink3,
    acc: acc ?? this.acc,
    acc2: acc2 ?? this.acc2,
    accSoft: accSoft ?? this.accSoft,
    accInk: accInk ?? this.accInk,
    blue: blue ?? this.blue,
    blueSoft: blueSoft ?? this.blueSoft,
    amber: amber ?? this.amber,
    amberHi: amberHi ?? this.amberHi,
    amberSoft: amberSoft ?? this.amberSoft,
    violet: violet ?? this.violet,
    violetSoft: violetSoft ?? this.violetSoft,
    red: red ?? this.red,
    redSoft: redSoft ?? this.redSoft,
    slate: slate ?? this.slate,
    slateSoft: slateSoft ?? this.slateSoft,
    accentPurple: accentPurple ?? this.accentPurple,
    accentBlue: accentBlue ?? this.accentBlue,
    accentTeal: accentTeal ?? this.accentTeal,
    accentGreen: accentGreen ?? this.accentGreen,
    accentOrange: accentOrange ?? this.accentOrange,
    accentRed: accentRed ?? this.accentRed,
    accentPink: accentPink ?? this.accentPink,
    accentIndigo: accentIndigo ?? this.accentIndigo,
    accentCyan: accentCyan ?? this.accentCyan,
    accentAmber: accentAmber ?? this.accentAmber,
    oledBg1: oledBg1 ?? this.oledBg1,
    oledBg2: oledBg2 ?? this.oledBg2,
    oledBg3: oledBg3 ?? this.oledBg3,
    oledBg4: oledBg4 ?? this.oledBg4,
    shadow: shadow ?? this.shadow,
    oledBg0: oledBg0 ?? this.oledBg0,
    scrim: scrim ?? this.scrim,
    transparent: transparent ?? this.transparent,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is BCPalette &&
          other.bg == bg &&
          other.bg1 == bg1 &&
          other.sur == sur &&
          other.sur2 == sur2 &&
          other.bd == bd &&
          other.bd2 == bd2 &&
          other.ink == ink &&
          other.ink2 == ink2 &&
          other.ink3 == ink3 &&
          other.acc == acc &&
          other.acc2 == acc2 &&
          other.accSoft == accSoft &&
          other.accInk == accInk &&
          other.blue == blue &&
          other.blueSoft == blueSoft &&
          other.amber == amber &&
          other.amberHi == amberHi &&
          other.amberSoft == amberSoft &&
          other.violet == violet &&
          other.violetSoft == violetSoft &&
          other.red == red &&
          other.redSoft == redSoft &&
          other.slate == slate &&
          other.slateSoft == slateSoft &&
          other.accentPurple == accentPurple &&
          other.accentBlue == accentBlue &&
          other.accentTeal == accentTeal &&
          other.accentGreen == accentGreen &&
          other.accentOrange == accentOrange &&
          other.accentRed == accentRed &&
          other.accentPink == accentPink &&
          other.accentIndigo == accentIndigo &&
          other.accentCyan == accentCyan &&
          other.accentAmber == accentAmber &&
          other.oledBg1 == oledBg1 &&
          other.oledBg2 == oledBg2 &&
          other.oledBg3 == oledBg3 &&
          other.oledBg4 == oledBg4 &&
          other.shadow == shadow &&
          other.oledBg0 == oledBg0 &&
          other.scrim == scrim &&
          other.transparent == transparent);

  @override
  int get hashCode => Object.hashAll([
    bg,
    bg1,
    sur,
    sur2,
    bd,
    bd2,
    ink,
    ink2,
    ink3,
    acc,
    acc2,
    accSoft,
    accInk,
    blue,
    blueSoft,
    amber,
    amberHi,
    amberSoft,
    violet,
    violetSoft,
    red,
    redSoft,
    slate,
    slateSoft,
    accentPurple,
    accentBlue,
    accentTeal,
    accentGreen,
    accentOrange,
    accentRed,
    accentPink,
    accentIndigo,
    accentCyan,
    accentAmber,
    oledBg1,
    oledBg2,
    oledBg3,
    oledBg4,
    shadow,
    oledBg0,
    scrim,
    transparent,
  ]);

  @override
  BCPalette lerp(ThemeExtension<BCPalette>? other, double t) {
    if (other is! BCPalette) return this;
    return BCPalette(
      bg: Color.lerp(bg, other.bg, t)!,
      bg1: Color.lerp(bg1, other.bg1, t)!,
      sur: Color.lerp(sur, other.sur, t)!,
      sur2: Color.lerp(sur2, other.sur2, t)!,
      bd: Color.lerp(bd, other.bd, t)!,
      bd2: Color.lerp(bd2, other.bd2, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      ink2: Color.lerp(ink2, other.ink2, t)!,
      ink3: Color.lerp(ink3, other.ink3, t)!,
      acc: Color.lerp(acc, other.acc, t)!,
      acc2: Color.lerp(acc2, other.acc2, t)!,
      accSoft: Color.lerp(accSoft, other.accSoft, t)!,
      accInk: Color.lerp(accInk, other.accInk, t)!,
      blue: Color.lerp(blue, other.blue, t)!,
      blueSoft: Color.lerp(blueSoft, other.blueSoft, t)!,
      amber: Color.lerp(amber, other.amber, t)!,
      amberHi: Color.lerp(amberHi, other.amberHi, t)!,
      amberSoft: Color.lerp(amberSoft, other.amberSoft, t)!,
      violet: Color.lerp(violet, other.violet, t)!,
      violetSoft: Color.lerp(violetSoft, other.violetSoft, t)!,
      red: Color.lerp(red, other.red, t)!,
      redSoft: Color.lerp(redSoft, other.redSoft, t)!,
      slate: Color.lerp(slate, other.slate, t)!,
      slateSoft: Color.lerp(slateSoft, other.slateSoft, t)!,
      accentPurple: Color.lerp(accentPurple, other.accentPurple, t)!,
      accentBlue: Color.lerp(accentBlue, other.accentBlue, t)!,
      accentTeal: Color.lerp(accentTeal, other.accentTeal, t)!,
      accentGreen: Color.lerp(accentGreen, other.accentGreen, t)!,
      accentOrange: Color.lerp(accentOrange, other.accentOrange, t)!,
      accentRed: Color.lerp(accentRed, other.accentRed, t)!,
      accentPink: Color.lerp(accentPink, other.accentPink, t)!,
      accentIndigo: Color.lerp(accentIndigo, other.accentIndigo, t)!,
      accentCyan: Color.lerp(accentCyan, other.accentCyan, t)!,
      accentAmber: Color.lerp(accentAmber, other.accentAmber, t)!,
      oledBg1: Color.lerp(oledBg1, other.oledBg1, t)!,
      oledBg2: Color.lerp(oledBg2, other.oledBg2, t)!,
      oledBg3: Color.lerp(oledBg3, other.oledBg3, t)!,
      oledBg4: Color.lerp(oledBg4, other.oledBg4, t)!,
      shadow: Color.lerp(shadow, other.shadow, t)!,
      oledBg0: Color.lerp(oledBg0, other.oledBg0, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
      transparent: Color.lerp(transparent, other.transparent, t)!,
    );
  }
}
