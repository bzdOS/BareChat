// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// covers: REQ-THEME-041
//
// One shape per kind of element, taken from the radius tokens.

import 'package:barechat/barechat/features/oled_theme.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/config/themes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ThemeData> _theme(
  WidgetTester tester,
  Brightness brightness, {
  Size size = const Size(1280, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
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

double _corner(ShapeBorder? shape) =>
    ((shape! as RoundedRectangleBorder).borderRadius as BorderRadius).topLeft.x;

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('${brightness.name}: component radii come from the tokens', (
      tester,
    ) async {
      final theme = await _theme(tester, brightness);
      for (final style in [
        theme.filledButtonTheme.style,
        theme.elevatedButtonTheme.style,
        theme.outlinedButtonTheme.style,
        theme.textButtonTheme.style,
      ]) {
        expect(_corner(style!.shape!.resolve({})), BCTokens.radiusButton);
      }
      final border = theme.inputDecorationTheme.border! as OutlineInputBorder;
      expect(border.borderRadius.topLeft.x, BCTokens.radiusInput);
      expect(_corner(theme.chipTheme.shape), BCTokens.radiusPill);
      expect(_corner(theme.cardTheme.shape), BCTokens.radiusCard);
      expect(_corner(theme.dialogTheme.shape), BCTokens.radiusCard);
      expect(_corner(theme.bottomSheetTheme.shape), BCTokens.radiusCard);
      expect(_corner(theme.popupMenuTheme.shape), BCTokens.radiusCard);
      expect(
        _corner(theme.menuTheme.style!.shape!.resolve({})),
        BCTokens.radiusCard,
      );
      expect(_corner(theme.listTileTheme.shape), BCTokens.radiusRow);
      expect(_corner(theme.snackBarTheme.shape), BCTokens.radiusInput);
    });
  }

  testWidgets('the OLED variant keeps the shapes', (tester) async {
    final oled = BareChatTheme.oledDark(await _theme(tester, Brightness.dark));
    expect(_corner(oled.dialogTheme.shape), BCTokens.radiusCard);
    expect(_corner(oled.bottomSheetTheme.shape), BCTokens.radiusCard);
    expect(oled.dialogTheme.backgroundColor, BCTokens.dark.oledBg2);
  });

  testWidgets('a phone layout keeps 48 px touch targets, a desktop one does '
      'not force them', (tester) async {
    final phone = await _theme(
      tester,
      Brightness.light,
      size: const Size(390, 844),
    );
    expect(
      phone.filledButtonTheme.style!.tapTargetSize,
      MaterialTapTargetSize.padded,
    );
    final desktop = await _theme(tester, Brightness.light);
    expect(desktop.filledButtonTheme.style!.tapTargetSize, isNull);
  });
}
