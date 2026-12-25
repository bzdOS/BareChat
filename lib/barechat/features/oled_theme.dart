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
    return base.copyWith(
      scaffoldBackgroundColor: BCTokens.dark.oledBg0,
      colorScheme: base.colorScheme.copyWith(
        surface: BCTokens.dark.oledBg0,
        // the list beside the work area is black too
        surfaceContainerLowest: BCTokens.dark.oledBg0,
        surfaceContainerLow: BCTokens.dark.oledBg1,
        surfaceContainer: BCTokens.dark.oledBg2,
        surfaceContainerHigh: BCTokens.dark.oledBg3,
        surfaceContainerHighest: BCTokens.dark.oledBg4,
      ),
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: BCTokens.dark.oledBg0,
        surfaceTintColor: BCTokens.dark.oledBg0,
      ),
      cardColor: BCTokens.dark.oledBg1,
      navigationBarTheme: base.navigationBarTheme.copyWith(
        backgroundColor: BCTokens.dark.oledBg0,
        indicatorColor: base.colorScheme.primary.withValues(alpha: 0.2),
      ),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: BCTokens.dark.oledBg2,
      ),
      dividerColor: palette.bd,
      // copyWith: a new DialogThemeData would drop the shape of the theme
      dialogTheme: base.dialogTheme.copyWith(
        backgroundColor: BCTokens.dark.oledBg2,
      ),
    );
  }
}
