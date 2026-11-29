// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The composer carries exactly one separator: the top border of its own
// container, which sits outside the input row. No vertical divider/bar may
// stand between the buttons and the field, and no line may overlap the row.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/barechat/ui/widgets/composer_focus_ring.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [360.0, 1000.0, 1280.0]) {
    testWidgets('composer has no stray lines at ${width.toInt()} dp', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = TextEditingController();
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const Spacer(),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 800),
                    child: ComposerFocusRing(
                      focusNode: focus,
                      child: BCInputBar(
                        controller: controller,
                        focusNode: focus,
                        onSend: () {},
                        onPickMedia: () {},
                        onEmoji: () {},
                        onVoice: () {},
                        onSticker: () {},
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);

      final bar = find.byType(BCInputBar);
      expect(
        find.descendant(of: bar, matching: find.byType(VerticalDivider)),
        findsNothing,
      );
      expect(
        find.descendant(of: bar, matching: find.byType(Divider)),
        findsNothing,
      );
      expect(
        find.descendant(of: bar, matching: find.byType(VerticalDivider)),
        findsNothing,
      );

      // Thin boxes (1-2 px in either dimension) anywhere in the subtree.
      final thin = <String>[];
      for (final e
          in find
              .descendant(of: bar, matching: find.byType(RenderObjectWidget))
              .evaluate()) {
        final ro = e.renderObject;
        if (ro is RenderBox && ro.hasSize) {
          final s = ro.size;
          if ((s.width > 0 && s.width <= 2 && s.height > 4) ||
              (s.height > 0 && s.height <= 2 && s.width > 4)) {
            thin.add('${e.widget.runtimeType} $s');
          }
        }
      }
      expect(thin, isEmpty, reason: 'stray thin boxes: $thin');

      // Border sides: only the container's own top border.
      final sides = <String>[];
      for (final w in tester.widgetList<DecoratedBox>(
        find.descendant(
          of: find.byType(ComposerFocusRing),
          matching: find.byType(DecoratedBox),
        ),
      )) {
        final d = w.decoration;
        if (d is BoxDecoration && d.border is Border) {
          final b = d.border! as Border;
          for (final e in {
            'top': b.top,
            'left': b.left,
            'right': b.right,
            'bottom': b.bottom,
          }.entries) {
            if (e.value.style != BorderStyle.none && e.value.width > 0) {
              sides.add(e.key);
            }
          }
        }
      }
      sides.sort();
      expect(sides, [
        'bottom',
        'top',
      ], reason: 'border sides in composer: $sides');

      // The top border is laid out outside the input row: the row (the
      // TextField) starts below the container's top edge plus border width.
      final barRect = tester.getRect(bar);
      final fieldRect = tester.getRect(find.byType(TextField).first);
      expect(fieldRect.top, greaterThanOrEqualTo(barRect.top + 1.0));
      expect(fieldRect.left, greaterThanOrEqualTo(barRect.left));
    });
  }
}
