// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// The first frame waits for nothing: the splash holds no text, and nothing
/// that reads a secret or loads data starts before it is drawn.
library;

import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/app/first_frame.dart';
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

  testWidgets('a start that lasts says so', (tester) async {
    await tester.pumpWidget(const BCSplashScreen());
    expect(find.byType(RichText), findsNothing);
    await tester.pump(BCSplashScreen.slowAfter);
    expect(find.byType(RichText), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  /// Whether [frameDrawn] has returned without a single frame pumped.
  Future<bool> returnsAtOnce(WidgetTester tester) async {
    var done = false;
    unawaited(frameDrawn().then((_) => done = true));
    await tester.idle();
    return done;
  }

  testWidgets('a background start waits for no frame', (tester) async {
    resetFrameWaits();
    addTearDown(resetFrameWaits);
    expect(await returnsAtOnce(tester), isFalse);
    await tester.pump();
    startWithoutFrames();
    expect(await returnsAtOnce(tester), isTrue);
  });

  testWidgets('a hidden window is not waited for, and a frame that does not '
      'come ends the waiting', (tester) async {
    resetFrameWaits();
    addTearDown(resetFrameWaits);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(await returnsAtOnce(tester), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    var done = false;
    unawaited(frameDrawn().then((_) => done = true));
    // Time passes and nothing draws.
    await tester.binding.delayed(const Duration(milliseconds: 600));
    await tester.idle();
    expect(done, isTrue);
    expect(await returnsAtOnce(tester), isTrue);
    await tester.pump();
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
