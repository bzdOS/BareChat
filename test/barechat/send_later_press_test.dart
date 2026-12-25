// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// "Send later" from the send button: a long press or the right button; a plain
// press sends at once.

import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/finders.g.dart';

void main() {
  Future<List<String>> press(
    WidgetTester tester,
    String text,
    Future<void> Function(Finder button) gesture,
  ) async {
    final done = <String>[];
    final controller = TextEditingController(text: text);
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCInputBar(
            controller: controller,
            focusNode: focus,
            onSend: () => done.add('send'),
            onPickMedia: () {},
            onEmoji: () {},
            onScheduleSend: () => done.add('later'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await gesture(ChatFinders.chatSendButtonByKey);
    await tester.pump(const Duration(seconds: 1));
    return done;
  }

  testWidgets('a press sends at once', (tester) async {
    expect(await press(tester, 'hi', tester.tap), ['send']);
  });
  testWidgets('a long press schedules and does not send', (tester) async {
    expect(await press(tester, 'hi', tester.longPress), ['later']);
  });
  testWidgets('the right button schedules and does not send', (tester) async {
    expect(
      await press(
        tester,
        'hi',
        (b) => tester.tap(b, buttons: kSecondaryMouseButton),
      ),
      ['later'],
    );
  });
  testWidgets('nothing typed, nothing to schedule', (tester) async {
    expect(await press(tester, '  ', tester.longPress), isEmpty);
  });
}
