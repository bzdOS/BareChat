// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/features/oled_theme.dart';
import 'package:flutter/material.dart';

/// Apply OLED overrides to a dark theme if the user has enabled OLED mode.
/// Returns the original theme unchanged if OLED is not active or not dark.
ThemeData maybeApplyOled(ThemeData theme, Brightness brightness) {
  if (brightness != Brightness.dark) return theme;
  if (!OledSettings.enabled) return theme;
  return BareChatTheme.oledDark(theme);
}
