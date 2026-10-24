// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-019 (FC #1867: "The last line of the message input field is
// partly obscured by the keyboard"). A prior audit pass (requirements/
// audit/other.xml) recorded this gap by reading chat_input.dart as an
// unconditional, non-scrollable Column with no keyboard-aware collapsing —
// true when that pass was written, but the exact same file was
// restructured since (under REQ-THEME-018/issue #2785, a parallel fix for
// extreme text-scale overflow — see composer_max_textscale_test.dart) into
// a ConstrainedBox(maxHeight: half the screen) wrapping a
// SingleChildScrollView, with the essential icon-row/TextField/Send row
// listed FIRST. That restructuring wasn't done "for" this requirement, but
// it changes the actual facts on the ground for it too, since the same
// overflow mechanism (composer taller than the space actually available)
// is what FC #1867 describes.
//
// composer_max_textscale_test.dart already proves that fix under extreme
// TEXT SCALE. This test drives the OTHER half of the same mechanism —  a
// realistic on-screen KEYBOARD (via MediaQuery.viewInsets, the same signal
// Scaffold.resizeToAvoidBottomInset itself reacts to — no real IME needed)
// eating a large chunk of a small phone screen — and checks the message
// field actually stays reachable ABOVE the keyboard line, not just
// "somewhere on screen".
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const screenHeight = 640.0;
  const screenWidth = 360.0;
  // ~44% of a small phone's screen height — a realistic, not extreme,
  // on-screen keyboard (Android/iOS keyboards commonly run 35-45% on a
  // small device).
  const keyboardHeight = 280.0;

  Future<void> pumpComposerWithKeyboard(
    WidgetTester tester, {
    required TextEditingController controller,
    required FocusNode focusNode,
  }) async {
    tester.view.physicalSize = const Size(screenWidth, screenHeight);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(viewInsets: const EdgeInsets.only(bottom: keyboardHeight)),
          child: child!,
        ),
        home: Scaffold(
          resizeToAvoidBottomInset: true,
          // Mirrors chat_view.dart's real layout: message list Expanded
          // above, BCInputBar as a plain non-flex Column child below — same
          // structure composer_max_textscale_test.dart uses.
          body: Column(
            children: [
              const Expanded(child: SizedBox.shrink()),
              BCInputBar(
                controller: controller,
                focusNode: focusNode,
                onSend: () {},
                onPickMedia: () {},
                onEmoji: () {},
                onVoice: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  // covers: REQ-MISC-019
  testWidgets(
    'REQ-MISC-019 (FC #1867): with a realistic keyboard open, the message '
    'field stays reachable above the keyboard line, not obscured behind it',
    (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await pumpComposerWithKeyboard(
        tester,
        controller: controller,
        focusNode: focusNode,
      );
      expect(tester.takeException(), isNull);

      final fieldFinder = find.byType(TextField);
      expect(fieldFinder, findsOneWidget);
      await tester.ensureVisible(fieldFinder);
      await tester.pump();
      expect(tester.takeException(), isNull);

      final fieldRect = tester.getRect(fieldFinder);
      const visibleAboveKeyboard = screenHeight - keyboardHeight;
      expect(
        fieldRect.bottom,
        lessThanOrEqualTo(visibleAboveKeyboard + 0.5),
        reason:
            'the message field (specifically its bottom edge, where a '
            'growing multi-line draft\'s last line lives) must stay above '
            'the keyboard, not obscured behind it — this is exactly FC '
            '#1867\'s complaint',
      );
      expect(fieldRect.top, greaterThanOrEqualTo(-0.5));
    },
  );

  // covers: REQ-MISC-019
  testWidgets(
    'REQ-MISC-019 (FC #1867): a growing multi-line draft still stays above '
    'the keyboard while the keyboard is open',
    (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await pumpComposerWithKeyboard(
        tester,
        controller: controller,
        focusNode: focusNode,
      );

      // A real multi-line draft (within maxLines: 5) — the exact case
      // FC #1867 describes ("the LAST LINE... is partly obscured").
      controller.text = 'line one\nline two\nline three\nline four';
      await tester.pump();
      expect(tester.takeException(), isNull);

      final fieldFinder = find.byType(TextField);
      await tester.ensureVisible(fieldFinder);
      await tester.pump();
      expect(tester.takeException(), isNull);

      final fieldRect = tester.getRect(fieldFinder);
      const visibleAboveKeyboard = screenHeight - keyboardHeight;
      expect(
        fieldRect.bottom,
        lessThanOrEqualTo(visibleAboveKeyboard + 0.5),
        reason:
            'the grown field\'s bottom (its last line) must still clear '
            'the keyboard line, not be pushed behind it',
      );
    },
  );
}
