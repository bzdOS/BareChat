// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// The first frame waits for nothing: the splash holds no text, and nothing
/// that reads a secret or loads data starts before it is drawn.
library;

import 'dart:io';

import 'package:barechat/barechat/ui/widgets/splash_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the splash lays out no text and animates nothing', (
    tester,
  ) async {
    for (final mode in ThemeMode.values) {
      await tester.pumpWidget(BCSplashScreen(themeMode: mode));
      expect(find.byType(RichText), findsNothing);
      expect(find.byType(EditableText), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);
    }
  });

  test('nothing slow starts before the splash is drawn', () {
    final main = File('lib/main.dart').readAsStringSync();
    final start = main.indexOf('Future<void> _start(');
    final drawn = main.indexOf('await frameDrawn();', start);
    expect(drawn, greaterThan(start));
    expect(main.indexOf('runApp(BCSplashScreen(', start), lessThan(drawn));
    final before = main
        .substring(start, drawn)
        .split('\n')
        .where((line) => !line.trimLeft().startsWith('//'))
        .join('\n');
    for (final call in <String>[
      'AppSettings.init',
      'AppState()',
      'AccountManager()',
      'openSecureStorage',
      'StoreKey',
      'RustSdkBackend',
      'initializeDateFormatting',
      'DevInspectServer',
    ]) {
      expect(before, isNot(contains(call)), reason: call);
    }
  });
}
