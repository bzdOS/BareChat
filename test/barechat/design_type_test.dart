// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// covers: REQ-THEME-041
//
// The dense sizes of the design are for the desktop; a phone reads larger; a
// size the user chose stays.

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/chat_row_styles.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  Future<double> size(String key, TargetPlatform platform) async {
    debugDefaultTargetPlatformOverride = platform;
    await AppState().init();
    return AppState().doubleOf(key);
  }

  test('nobody chose: 13 on a desktop, 14 on a phone', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await size(SettingKeys.fontSize, TargetPlatform.linux), 13);
    expect(await size(SettingKeys.fontSize, TargetPlatform.android), 14);
    expect(await size(SettingKeys.bubbleRadius, TargetPlatform.linux), 14);
  });

  test('a chosen size stays on every platform', () async {
    SharedPreferences.setMockInitialValues({
      SettingKeys.fontSize: 18.0,
      SettingKeys.bubbleRadius: 8.0,
    });
    expect(await size(SettingKeys.fontSize, TargetPlatform.linux), 18);
    expect(await size(SettingKeys.fontSize, TargetPlatform.android), 18);
    expect(await size(SettingKeys.bubbleRadius, TargetPlatform.windows), 8);
  });

  test('the stored 0 of a theme reset reads as the default', () async {
    SharedPreferences.setMockInitialValues({SettingKeys.fontSize: 0.0});
    expect(await size(SettingKeys.fontSize, TargetPlatform.windows), 13);
  });

  test('the chat list row: design sizes on a desktop, larger on a phone', () {
    final theme = ThemeData();
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(chatRowTitleStyle().fontSize, BCTokens.sizeItemTitle);
    expect(chatRowPreviewStyle(theme).fontSize, BCTokens.sizeBodySmall);
    expect(chatRowTimeStyle(theme).fontSize, BCTokens.sizeMeta);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(chatRowTitleStyle().fontSize, 16);
    expect(chatRowPreviewStyle(theme).fontSize, 14);
    expect(chatRowTimeStyle(theme).fontSize, 12);
  });
}
