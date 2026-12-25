// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-018 (issue #2785): "Text input field remains fully usable and
// not clipped or cut off" when Android's font size AND display size are
// both set to maximum. A prior audit pass left this VERDICT="unclear"
// because it's a rendering question that
// needs to actually run the composer under an aggressive text scale, which
// static reading can't settle.
//
// This test does exactly that: it pumps the REAL, currently-shipped
// `BCInputBar` composer (lib/barechat/ui/widgets/chat_input.dart) — not a
// mock or a simplified reproduction — inside a MediaQuery with
// `TextScaler.linear(2.0)` and `TextScaler.linear(3.0)` (Android's maximum
// combined font + display scale lands roughly in the 2.0-3.0x effective
// range) on a small-ish phone screen, and checks:
//   (a) no overflow exception (tester.takeException()),
//   (b) the TextField is actually visible/tappable, not zero-height or
//       clipped, and the Send button stays reachable (findable, positive
//       size, scrollable into view) alongside it,
//   (c) typed multi-line text grows the field (per its maxLines: 5,
//       minLines: 1) instead of being silently truncated.
//
// Two real bugs this test caught in the shipped code (both fixed in
// chat_input.dart, see the comments at each fix):
//   1. The "Reactions" row (a fixed, non-scrollable Row of text-scaled
//      Text/TextButton children) overflowed horizontally by 65-244px.
//   2. The composer's total footer height (hint text + icon row + toolbar +
//      reactions, none of it scrollable) overflowed the WHOLE screen height
//      by 22-544px once the message list above it was squeezed down —
//      because chat_view.dart hands this composer an unbounded max height
//      (it's a plain, non-flex Column child), a plain Column had nowhere to
//      go but overflow.
// Honesty note: the fix (capping the composer to half the screen height and
// making it internally scrollable) means that at the most extreme end of
// this range, reaching the Send button can require a small scroll rather
// than it always being on-screen with zero scrolling — this test verifies
// "reachable via ensureVisible", not "always fully visible with no
// scrolling", which is what the fix actually delivers and is honest about.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpComposer(
    WidgetTester tester, {
    required double textScale,
    required Size size,
    required TextEditingController controller,
    required FocusNode focusNode,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          // Mirrors the real placement in chat_view.dart: the message list
          // takes an Expanded, and BCInputBar sits below it as a plain,
          // non-flex Column child sized to its own intrinsic height — see
          // chat_view.dart's `Column(children: [..., Expanded(child: Stack(
          // ...message list...)), ..., _withComposerFocusRing(composer), ...])`.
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

  // Android's accessibility settings max out font scale around 1.3x and
  // display size around 1.5x-2x, compounding to roughly 2x-3x effective
  // text scaling — test both ends of that range, on a small phone screen
  // (360x640 is close to Android's common "small" width class).
  for (final scale in [2.0, 3.0]) {
    testWidgets(
      'REQ-THEME-018: composer stays usable at ${scale}x text scale on a '
      'small screen — no overflow, field visible, send button reachable',
      (tester) async {
        final controller = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await pumpComposer(
          tester,
          textScale: scale,
          size: const Size(360, 640),
          controller: controller,
          focusNode: focusNode,
        );

        // (a) No overflow/layout exception at this text scale.
        expect(tester.takeException(), isNull);

        // (b) The TextField itself exists, is scrollable into view, and is
        // non-degenerate once visible — not zero-height, not larger than
        // the whole screen.
        final fieldFinder = find.byType(TextField);
        expect(fieldFinder, findsOneWidget);
        await tester.ensureVisible(fieldFinder);
        await tester.pump();
        expect(tester.takeException(), isNull);
        final fieldSize = tester.getSize(fieldFinder);
        expect(
          fieldSize.height,
          greaterThan(20),
          reason:
              'the message TextField must not be squashed to near-zero height',
        );
        expect(
          fieldSize.height,
          lessThan(640),
          reason:
              'the message TextField must not balloon past the whole screen',
        );
        final fieldRect = tester.getRect(fieldFinder);
        expect(
          fieldRect.bottom,
          lessThanOrEqualTo(640.5),
          reason:
              'once scrolled into view, the field must actually be on-screen',
        );
        expect(fieldRect.top, greaterThanOrEqualTo(-0.5));

        // The Send button remains present, sized, and reachable (scrollable
        // into view) alongside the (possibly much taller) scaled-up
        // TextField and hint labels — capped-height + scrollable composer
        // means "reachable", not necessarily "on the first unscrolled
        // screenful" at the most extreme end of this range.
        // With an empty field and a voice callback wired, the send control
        // shows a mic (the same button turns into Send once text is typed),
        // so it is found by its key rather than by the Send icon.
        final sendFinder = find.byKey(ChatKeys.chatSendButton);
        expect(sendFinder, findsOneWidget);
        await tester.ensureVisible(sendFinder);
        await tester.pump();
        expect(tester.takeException(), isNull);
        final sendSize = tester.getSize(sendFinder);
        expect(sendSize.width, greaterThan(0));
        expect(sendSize.height, greaterThan(0));
        final sendRect = tester.getRect(sendFinder);
        expect(
          sendRect.bottom,
          lessThanOrEqualTo(640.5),
          reason: 'once scrolled into view, Send must actually be on-screen',
        );

        // (c) Typing enables Send (proves the button + field are both live,
        // not inert behind an invisible overlay).
        await tester.enterText(fieldFinder, 'hello');
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          find.descendant(of: sendFinder, matching: findGlyph(BCIcons.send)),
          findsOneWidget,
          reason: 'with text in the field the control must be Send, not mic',
        );
        final sendButton = tester.widget<IconButton>(sendFinder);
        expect(
          sendButton.onPressed,
          isNotNull,
          reason: 'Send must become tappable once text is entered',
        );
      },
    );
  }

  testWidgets(
    'REQ-THEME-018: at 3x text scale, a multi-line draft GROWS the field '
    'instead of clipping/truncating it (per maxLines: 5, minLines: 1)',
    (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await pumpComposer(
        tester,
        textScale: 3.0,
        size: const Size(360, 640),
        controller: controller,
        focusNode: focusNode,
      );
      final fieldFinder = find.byType(TextField);
      await tester.ensureVisible(fieldFinder);
      await tester.pump();
      final oneLineHeight = tester.getSize(fieldFinder).height;

      // Fill in 4 lines (within maxLines: 5) — a real draft a user might be
      // part-way through composing.
      controller.text = 'line one\nline two\nline three\nline four';
      await tester.pump();

      expect(tester.takeException(), isNull);
      final fourLineHeight = tester.getSize(fieldFinder).height;
      expect(
        fourLineHeight,
        greaterThan(oneLineHeight * 1.5),
        reason:
            'the field must grow to show more of a multi-line draft at '
            '3x text scale, not stay pinned at its 1-line height (which '
            'would silently hide typed text)',
      );
      // Reachable (scrollable to) after growing — NOT necessarily "the
      // whole field fits on one unscrolled screenful". At 3x text scale, 4
      // lines of text can legitimately be taller than half the screen
      // (this device is only 640px tall); ensureVisible aligns the TOP of
      // the field into view, which is what "reachable, not cut off" means
      // here — the alternative (an ancestor silently clipping/erroring
      // instead of scrolling) is what was actually fixed, and is what
      // `takeException()` below rules out.
      await tester.ensureVisible(fieldFinder);
      await tester.pump();
      expect(tester.takeException(), isNull);
      final rect = tester.getRect(fieldFinder);
      expect(rect.top, greaterThanOrEqualTo(-0.5));
      expect(
        rect.top,
        lessThan(640),
        reason:
            'the top of the field (where typing happens) must be reachable on-screen',
      );

      // Beyond maxLines: 5 the field caps its OWN height and becomes
      // internally scrollable rather than growing forever — confirm going
      // further still doesn't throw and the field is still reachable.
      controller.text =
          'line one\nline two\nline three\nline four\nline five\nline six\nline seven';
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(fieldFinder);
      await tester.pump();
      expect(tester.takeException(), isNull);
      final cappedRect = tester.getRect(fieldFinder);
      expect(cappedRect.top, greaterThanOrEqualTo(-0.5));
      expect(cappedRect.top, lessThan(640));
    },
  );
}
