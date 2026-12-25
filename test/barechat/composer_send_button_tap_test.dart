// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Repro for the on-device report "the send button does not commit, only
// IME Enter does": type into the real BCInputBar, tap the real send
// button, and require onSend to fire — the same callback the IME
// onSubmitted path calls. If this passes while the device still fails,
// the tap never reaches the button there (overlay/focus eating it), not
// the callback wiring.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';
import 'support/finders.g.dart';

void main() {
  testWidgets('tapping send with text calls onSend', (tester) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    var sends = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCInputBar(
            controller: controller,
            focusNode: focusNode,
            onSend: () => sends++,
            onPickMedia: () {},
          ),
        ),
      ),
    );

    // Disabled while empty, like on the device before typing.
    expect(
      tester
          .widget<IconButton>(ChatFinders.chatSendButtonByKey)
          .onPressed,
      isNull,
    );

    await tester.enterText(find.byType(TextField), 'hello room');
    await tester.pump();

    // Typing rebuilds the button into the enabled state.
    expect(
      tester
          .widget<IconButton>(ChatFinders.chatSendButtonByKey)
          .onPressed,
      isNotNull,
    );

    await tester.tap(ChatFinders.chatSendButtonByKey);
    await tester.pump();
    expect(
      sends,
      1,
      reason: 'tap on the send button must commit like IME Enter does',
    );
  });

  testWidgets(
    'a staged attachment with no text is Send, even with voice wired',
    (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);
      var sends = 0;
      var voices = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () => sends++,
              onPickMedia: () {},
              onVoice: () => voices++,
              hasPendingAttachment: true,
            ),
          ),
        ),
      );

      // The control is the send icon, not the microphone.
      expect(find.ancestor(of: findGlyph(BCIcons.mic), matching: find.byType(IconButton)), findsNothing);
      await tester.tap(ChatFinders.chatSendButtonByKey);
      await tester.pump();
      expect(sends, 1, reason: 'a captionless attachment must be sendable');
      expect(voices, 0, reason: 'must not start a recording');
    },
  );
}
