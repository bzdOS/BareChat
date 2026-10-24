// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-012 (#2572): Ctrl+Q/Cmd+Q should quit the app from anywhere in
/// the widget tree. `quitApp()` goes through `SystemNavigator.pop()`, which
/// is a `SystemChannels.platform` method call — mocked here the same way
/// bug_report_page_test.dart mocks `Clipboard.setData`, since actually
/// exiting the test process is obviously not something a test can do.
import 'package:barechat/barechat/features/quit_shortcut.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final popCalls = <String>[];

  setUp(() {
    popCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemNavigator.pop') {
            popCalls.add(call.method);
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: QuitShortcuts(child: Scaffold(body: TextField(autofocus: true))),
      ),
    );
    await tester.pump();
  }

  // This suite runs on the Linux test host, so PlatformInfos.isDesktop
  // (which reads dart:io's Platform.isLinux/isMacOS/isWindows) is true —
  // exercising the real, non-gated desktop code path rather than the
  // mobile no-op branch.
  // covers: REQ-PLAT-012
  testWidgets('Ctrl+Q quits the app', (tester) async {
    await pumpApp(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyQ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyQ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(popCalls, ['SystemNavigator.pop']);
  });

  // covers: REQ-PLAT-012
  testWidgets('Cmd+Q (meta+Q) also quits the app', (tester) async {
    await pumpApp(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyQ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyQ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();

    expect(popCalls, ['SystemNavigator.pop']);
  });

  // covers: REQ-PLAT-012
  testWidgets('plain Q with no modifier does not quit', (tester) async {
    await pumpApp(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyQ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyQ);
    await tester.pump();

    expect(popCalls, isEmpty);
  });
}
