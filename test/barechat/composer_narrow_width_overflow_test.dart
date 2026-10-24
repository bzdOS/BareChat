// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Regression test for ux-finding's composer overflow: on a real TECNO BG6
// (360 logical dp wide) the composer's main row held EIGHT fixed-48dp
// buttons — chat_view.dart enables every optional callback (voice,
// stickers, paste-image, send-later, self-destruct) — ≈ 416dp of fixed
// width against ~344dp of viewport. The Row overflowed ~72-90px (visible
// clipping of the trailing buttons) and the Expanded text field was
// squeezed to nothing. This is the same defect class the UX pass made
// mechanically detectable in chat_view_header_overflow_repro_test.dart:
// a RenderFlex overflow IS a tester.takeException() at a fixed viewport.
//
// The fix (chat_input.dart) switches the row below _composerWideMinWidth
// (560) to a horizontally-scrollable leading cluster + a 2:1 field share —
// the same "scroll, not clip" remedy this file's REQ-THEME-018
// quick-reactions row already established. Wide layouts must be unchanged.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Every optional callback enabled — exactly the BCInputBar construction
  // chat_view.dart ships on Android (see its `composer = BCInputBar(` call).
  Widget bar(TextEditingController controller, FocusNode focusNode) =>
      BCInputBar(
        controller: controller,
        focusNode: focusNode,
        onSend: () {},
        onPickMedia: () {},
        onEmoji: () {},
        onVoice: () {},
        onSticker: () {},
        onPasteImage: () {},
        onScheduleSend: () {},
        selfDestructTimer: null,
        onSelfDestructTimerChanged: (_) {},
      );

  Future<List<Object>> pumpAndDrain(
    WidgetTester tester,
    Size logicalSize,
  ) async {
    tester.view.physicalSize = logicalSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: bar(controller, focusNode))),
    );
    await tester.pump();

    final exceptions = <Object>[];
    var e = tester.takeException();
    while (e != null) {
      exceptions.add(e);
      e = tester.takeException();
    }
    return exceptions;
  }

  testWidgets(
    'ux-finding: composer row does not overflow at a 360dp phone width, '
    'and every control stays in the tree (scrollable, not clipped)',
    (tester) async {
      final exceptions = await pumpAndDrain(tester, const Size(360, 800));
      expect(
        exceptions.where(
          (ex) => ex.toString().contains('RenderFlex overflowed'),
        ),
        isEmpty,
        reason:
            'the composer main row still overflows at a narrow phone '
            'width — see this file\'s header comment for the 8x48dp '
            'arithmetic',
      );

      // The remedy is scrollability: with all 8 fixed-48dp buttons off-screen
      // in a 360dp viewport, the ones not visible must still be reachable —
      // i.e. present in the tree and hittable after scrolling, never dropped.
      expect(find.byIcon(Icons.send), findsOneWidget);
      expect(find.byIcon(Icons.emoji_emotions_outlined), findsOneWidget);
      expect(find.byIcon(Icons.schedule_send_outlined), findsOneWidget);
      expect(find.byIcon(Icons.timer_outlined), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byIcon(Icons.content_paste),
        200,
        // The bar carries TWO horizontal Scrollables — the main-row cluster
        // AND the always-present quick-reactions row below it — and the main
        // row comes first in tree order.
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.horizontal,
            )
            .first,
      );
      expect(find.byIcon(Icons.content_paste), findsOneWidget);

      // The text field must keep a usable share (the 2:1 flex split), not
      // the pre-fix squeeze-to-nothing.
      final fieldSize = tester.getSize(find.byType(TextField));
      expect(
        fieldSize.width,
        greaterThan(100),
        reason:
            'the composer text field is narrower than 100 logical px '
            'at a 360dp viewport — the 2:1 field/cluster split regressed',
      );
    },
  );

  testWidgets(
    'wide layouts are unchanged: no overflow and no scrollable cluster '
    'at a 900dp desktop width',
    (tester) async {
      final exceptions = await pumpAndDrain(tester, const Size(900, 800));
      expect(
        exceptions.where(
          (ex) => ex.toString().contains('RenderFlex overflowed'),
        ),
        isEmpty,
      );
      // Wide layout keeps every button fixed and on-screen: nothing may sit
      // beyond the right edge (a scrolled-out cluster button would). The
      // quick-reactions row's own horizontal Scrollable always exists, so
      // the branch is distinguished by position, not by scrollable count.
      expect(
        tester.getRect(find.byIcon(Icons.content_paste)).right,
        lessThan(900),
      );
      expect(
        tester.getRect(find.byIcon(Icons.schedule_send_outlined)).right,
        lessThan(900),
      );
      expect(find.byIcon(Icons.content_paste), findsOneWidget);
    },
  );
}
