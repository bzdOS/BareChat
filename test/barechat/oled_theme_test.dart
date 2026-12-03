// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/oled_theme.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('OledSettings', () {
    // covers: REQ-THEME-026 C1
    test('defaults to disabled', () {
      expect(OledSettings.enabled, false);
    });

    test(
      'toggling oledMode through AppState flips OledSettings.enabled',
      () async {
        SharedPreferences.setMockInitialValues({});
        final state = AppState();
        expect(OledSettings.enabled, isFalse);
        await state.setBool(SettingKeys.oledMode, true);
        expect(OledSettings.enabled, isTrue);
        await state.setBool(SettingKeys.oledMode, false);
        expect(OledSettings.enabled, isFalse);
      },
    );
  });

  group('BareChatTheme', () {
    // covers: REQ-THEME-026 C2
    test('oledDark overrides scaffold background to black', () {
      final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
      final oled = BareChatTheme.oledDark(base);
      expect(oled.scaffoldBackgroundColor, equals(Colors.black));
    });

    test('oledDark sets card color to near-black', () {
      final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
      final oled = BareChatTheme.oledDark(base);
      expect(oled.cardColor, equals(const Color(0xFF050505)));
    });

    test('oledDark preserves primary color', () {
      final base = ThemeData(
        brightness: Brightness.dark,
        colorSchemeSeed: Colors.green,
        useMaterial3: true,
      );
      final oled = BareChatTheme.oledDark(base);
      expect(oled.colorScheme.primary, equals(base.colorScheme.primary));
    });
  });
}
