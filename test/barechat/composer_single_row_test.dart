// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A1 — the composer is an input row, not a toolbar.
//
// The audit frame showed the conversation down to ~150px on a 1280x800
// screen because two permanent rows stood under the input: six formatting
// buttons and a strip of five reaction emojis. Neither row carried
// information that was asked for there — reactions live on the message
// (long-press), and formatting was reachable from a selection — so both were
// a cost paid on every frame.
//
// What is pinned here is the SHAPE, not the look: one row of controls, the
// formatting commands behind one button, and the same behaviour behind the
// move. Each test names what it would catch coming back.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

void main() {
  late TextEditingController controller;
  late FocusNode focusNode;

  setUp(() {
    controller = TextEditingController();
    focusNode = FocusNode();
  });

  tearDown(() {
    controller.dispose();
    focusNode.dispose();
  });

  Future<void> pumpComposer(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCInputBar(
            controller: controller,
            focusNode: focusNode,
            onSend: () {},
            onPickMedia: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the permanent formatting row is gone', (tester) async {
    await pumpComposer(tester);

    // Falsification: with the old row in place this finds six IconButtons
    // standing under the input, and the composer's height grows by 48px on
    // every frame for controls nobody was using.
    expect(find.byIcon(Icons.format_bold), findsNothing);
    expect(find.byIcon(Icons.format_italic), findsNothing);
    expect(find.byIcon(Icons.format_quote), findsNothing);
    expect(find.byIcon(Icons.link), findsNothing);
  });

  testWidgets('the permanent reaction strip is gone', (tester) async {
    await pumpComposer(tester);

    for (final emoji in ['👍', '❤️', '😂', '😮', '🙏']) {
      expect(
        find.text(emoji),
        findsNothing,
        reason:
            '$emoji belongs to the message (long-press), not to the '
            'composer',
      );
    }
  });

  testWidgets('one button stands in for the formatting row', (tester) async {
    await pumpComposer(tester);

    expect(find.byIcon(Icons.text_fields), findsOneWidget);
    expect(find.byIcon(Icons.text_fields), findsOneWidget);
  });

  testWidgets('the menu still carries all six commands, by name', (
    tester,
  ) async {
    await pumpComposer(tester);
    await tester.tap(find.byIcon(Icons.text_fields));
    await tester.pumpAndSettle();

    for (final command in [
      'Bold',
      'Italic',
      'Strikethrough',
      'Inline code',
      'Quote',
      'Link',
    ]) {
      expect(
        find.text(command),
        findsOneWidget,
        reason:
            '$command must survive the move — the commands did not '
            'change, only where they live',
      );
    }
  });

  testWidgets('picking a command still wraps the selection', (tester) async {
    // The behaviour assertion, not the shape one: if the menu only looked
    // right, this is what would catch it.
    controller.text = 'hello';
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    await pumpComposer(tester);

    await tester.tap(find.byIcon(Icons.text_fields));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bold'));
    await tester.pumpAndSettle();

    expect(
      controller.text,
      '**hello**',
      reason: 'the same two strings the old row passed to the wrapper',
    );
  });

  testWidgets('nothing stands below the input row', (tester) async {
    // The geometric statement behind "one row": the composer ends just below
    // its own controls. The two rows this replaced added 96px of always-there
    // furniture under the field, and on a phone that is the difference between
    // a usable draft area and three lines of it.
    await pumpComposer(tester);

    final composer = tester.getRect(find.byType(BCInputBar));
    final send = tester.getRect(find.byKey(ChatKeys.chatSendButton));

    expect(
      composer.bottom - send.bottom,
      lessThan(24),
      reason:
          'anything taller than a row of padding under the send button '
          'means a control came back below the input',
    );
  });

  testWidgets('nothing in the composer overflows at a phone width', (
    tester,
  ) async {
    // The overflow the audit recorded was a consequence of the rows; with one
    // row left, the narrow case must be clean on its own.
    await pumpComposer(tester, size: const Size(360, 640));
    expect(tester.takeException(), isNull);
  });
}
