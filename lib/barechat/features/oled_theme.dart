// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/material.dart';

/// OLED mode — persisted via the codegen settings pipeline
/// (requirements/settings.xml → AppState.oledMode).
class OledSettings {
  static bool get enabled => AppState().boolOf(SettingKeys.oledMode);
}

class BareChatTheme {
  static ThemeData oledDark(ThemeData base) {
    final palette = base.extension<BCPalette>() ?? BCTokens.dark;
    // Fixed on purpose: OLED mode is pure black plus a near-black ramp (0x05..0x14)
    // so pixels switch off; the design system defines no OLED surfaces.
    return base.copyWith(
      scaffoldBackgroundColor: Colors.black,
      colorScheme: base.colorScheme.copyWith(
        surface: Colors.black,
        surfaceContainerLow: const Color(0xFF050505),
        surfaceContainer: const Color(0xFF0A0A0A),
        surfaceContainerHigh: const Color(0xFF0F0F0F),
        surfaceContainerHighest: const Color(0xFF141414),
      ),
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: Colors.black,
        surfaceTintColor: Colors.black,
      ),
      cardColor: const Color(0xFF050505),
      navigationBarTheme: base.navigationBarTheme.copyWith(
        backgroundColor: Colors.black,
        indicatorColor: base.colorScheme.primary.withValues(alpha: 0.2),
      ),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: const Color(0xFF0A0A0A),
      ),
      dividerColor: palette.bd,
      dialogTheme: DialogThemeData(backgroundColor: const Color(0xFF0A0A0A)),
    );
  }
}
