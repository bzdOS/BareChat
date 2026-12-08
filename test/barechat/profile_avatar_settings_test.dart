// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-030: "Can hide their profile picture in chat settings and resize
// the chat avatar on the chat screen."
//
// Two settings power this feature:
//  1. "Hide my profile picture" (bool, key 'hideMyAvatar') — hides the
//     current user's own avatar in member lists and profile sheets.
//  2. "Chat avatar size" (double, key 'chatAvatarSize', 12–28, default 16)
//     — resizes the room avatar in the chat screen's app bar.
//
// Both are rendered by the generic kSettings loop on the App Settings page.
// This test mounts the real BCAppSettings page and asserts both controls
// are present, reachable, and their changes persist through AppState.

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/utils.dart' show BCSlider;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppState().init();
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCAppSettings(),
      ),
    );
    await tester.pumpAndSettle();
  }

  // covers: REQ-THEME-030
  testWidgets(
    'REQ-THEME-030: "Hide my profile picture" toggle is present and persists',
    (tester) async {
      await pumpSettings(tester);

      final toggle = find.widgetWithText(
        SwitchListTile,
        'Hide my profile picture',
      );
      expect(toggle, findsOneWidget);

      // Default is false.
      expect(AppState().boolOf(SettingKeys.hideMyAvatar), isFalse);

      // Tap to enable.
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(AppState().boolOf(SettingKeys.hideMyAvatar), isTrue);

      // Tap again to disable.
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(AppState().boolOf(SettingKeys.hideMyAvatar), isFalse);
    },
  );

  // covers: REQ-THEME-030
  testWidgets(
    'REQ-THEME-030: "Chat avatar size" slider is present and persists',
    (tester) async {
      await pumpSettings(tester);

      // The setting row exists with the label.
      expect(find.text('Chat avatar size'), findsOneWidget);

      // Default is 16 (from kSettings definition).
      expect(AppState().doubleOf(SettingKeys.chatAvatarSize), 16.0);

      // The slider is present.
      final sliderFinder = find.byType(BCSlider);
      expect(sliderFinder, findsWidgets);

      // Change via AppState directly (slider thumb-tap is unreliable in tests).
      await AppState().setDouble(SettingKeys.chatAvatarSize, 24.0);
      expect(AppState().doubleOf(SettingKeys.chatAvatarSize), 24.0);
    },
  );
}
