// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The unread jump used to compute its scroll target as `120.0 * (marker - 1)`
// — one fixed height per message. Bubble height follows the text's line count,
// so that arithmetic lands the viewport short or long of its target.
//
// The failure is silent and specific. The row is still built, still has a real
// rect, and the semantics tree still reports it; but it ends up above the top
// edge, which flags it `hidden`, leaves it unpainted, and drops it from the
// platform accessibility tree. uiautomator then reports an empty timeline
// while nothing anywhere reports an error.
//
// The heights below are the ones measured from a committed three-message
// capture: 81.5, 154.5 and 124.5 px.
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Bubble heights measured from a real capture, oldest first. The list below
/// is reversed, so index 0 is the newest (the 81.5 px one) and index 2 the
/// oldest (124.5 px) — the ordering the timeline actually uses.
const List<double> measuredHeights = <double>[81.5, 154.5, 124.5];

const double viewportHeight = 300.0;

void main() {
  // covers: the unread-marker jump must land on the row it was asked for
  group('unread jump measures the layout instead of assuming it', () {
    testWidgets('target row is fully inside the viewport after the jump', (
      WidgetTester tester,
    ) async {
      final controller = ScrollController();
      // Two keys: the target row, and the list's own viewport.
      final targetKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: viewportHeight,
              width: 400.0,
              child: ListView.builder(
                controller: controller,
                reverse: true,
                itemCount: measuredHeights.length,
                itemBuilder: (BuildContext context, int index) {
                  return SizedBox(
                    key: index == measuredHeights.length - 1 ? targetKey : null,
                    height: measuredHeights[index],
                    child: Text('row $index'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The oldest row is the target: with reverse:true it sits furthest from
      // offset 0, so it is the one a jump has to travel to reach.
      final box = targetKey.currentContext!.findRenderObject()! as RenderBox;
      expect(box.hasSize, isTrue);

      final position = controller.position;
      final revealed = revealOffsetFor(box, position);
      expect(
        revealed,
        isNotNull,
        reason: 'a row inside a scrollable must always yield an offset',
      );

      controller.jumpTo(revealed!);
      await tester.pumpAndSettle();

      // Fully visible means every edge of the row is inside the viewport's.
      // Both rects are taken in the same (global) space — a scroll offset and
      // a global coordinate are not comparable, which is a mistake this test
      // made once already.
      final viewportBox = tester.renderObject<RenderBox>(find.byType(ListView));
      final rowTopLeft = box.localToGlobal(Offset.zero);
      final rowRect = rowTopLeft & box.size;
      final viewportRect =
          viewportBox.localToGlobal(Offset.zero) & viewportBox.size;

      expect(
        rowRect.top,
        greaterThanOrEqualTo(viewportRect.top - 0.5),
        reason:
            'row top ${rowRect.top} must not sit above the viewport top '
            '${viewportRect.top}',
      );
      expect(
        rowRect.bottom,
        lessThanOrEqualTo(viewportRect.bottom + 0.5),
        reason:
            'row bottom ${rowRect.bottom} must not sit below the '
            'viewport bottom ${viewportRect.bottom}',
      );

      controller.dispose();
    });

    testWidgets('the old fixed-height arithmetic misses this row', (
      WidgetTester tester,
    ) async {
      // Not a regression guard on production code — a measurement of how far
      // the replaced assumption was off, kept so the number cannot quietly
      // change if the real bubble heights are re-measured one day.
      final controller = ScrollController();
      final targetKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: viewportHeight,
              width: 400.0,
              child: ListView.builder(
                controller: controller,
                reverse: true,
                itemCount: measuredHeights.length,
                itemBuilder: (BuildContext context, int index) {
                  return SizedBox(
                    key: index == measuredHeights.length - 1 ? targetKey : null,
                    height: measuredHeights[index],
                    child: Text('row $index'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final box = targetKey.currentContext!.findRenderObject()! as RenderBox;
      final position = controller.position;
      final measured = revealOffsetFor(box, position)!;
      // marker == 2 (the oldest of three), so the old code asked for
      // 120.0 * (2 - 1) = 120.0 — one fixed height for one message.
      const double assumed = 120.0;
      expect(
        (measured - assumed).abs(),
        greaterThan(1.0),
        reason:
            'measured=$measured vs assumed=$assumed: if these ever match, '
            'the constant stopped being wrong and this test has lost its point',
      );

      controller.dispose();
    });
  });
}
