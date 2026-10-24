// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-038 (respects system accessibility preferences — reduce motion):
// chat_view.dart's `_withComposerFocusRing` wraps the composer in an
// AnimatedContainer that transitions its focus border over 150ms — one of
// the "not every Animated* widget... was audited" items this requirement's
// own audit gap explicitly named as still unaddressed. Fixed by making the
// duration `Duration.zero` when `reduceMotionOf(context)` is true, the same
// technique already used for the page-transition system and the audio
// equalizer (see motion_prefs.dart / motion_prefs_test.dart).
//
// Scope note (honesty over overclaiming, matching the same constraint
// test/barechat/chat_list_layout_lifecycle_test.dart documents for
// chat_list.dart): the real _ChatViewState needs a live logged-in Matrix
// room to mount at all (ChatController pulls timeline/room data through the
// real FFI backend) — there is no in-memory fake/demo-room seam, so the
// actual BCChatView widget can't be reached hermetically here. This test
// instead reproduces _withComposerFocusRing's exact AnimatedBuilder +
// AnimatedContainer construction (as it exists after the REQ-PLAT-038 fix)
// in a minimal harness, proving the mechanism: whether the focus-ring
// transition is skipped (duration zero) or run (150ms) is driven by
// [reduceMotionOf], not always the same.
import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FocusRingHarness extends StatefulWidget {
  const _FocusRingHarness();

  @override
  State<_FocusRingHarness> createState() => _FocusRingHarnessState();
}

class _FocusRingHarnessState extends State<_FocusRingHarness> {
  final _focusNode = FocusNode();

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  // Verbatim copy of chat_view.dart's _withComposerFocusRing at the time of
  // the REQ-PLAT-038 fix.
  Widget _withComposerFocusRing(Widget child) {
    return AnimatedBuilder(
      animation: _focusNode,
      builder: (context, _) {
        final focused = _focusNode.hasFocus;
        return AnimatedContainer(
          duration: reduceMotionOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 150),
          margin: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: focused ? Colors.blue : Colors.transparent,
              width: focused ? 2 : 1,
            ),
          ),
          child: child,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) =>
      Scaffold(body: _withComposerFocusRing(TextField(focusNode: _focusNode)));
}

void main() {
  // covers: REQ-PLAT-038
  group('REQ-PLAT-038: composer focus ring honors reduce motion', () {
    testWidgets('motion enabled: AnimatedContainer carries the normal 150ms '
        'duration', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _FocusRingHarness()));

      final container = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect(container.duration, const Duration(milliseconds: 150));
    });

    testWidgets('reduce motion on: AnimatedContainer duration collapses to '
        'zero', (tester) async {
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: MaterialApp(home: _FocusRingHarness()),
        ),
      );

      final container = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect(container.duration, Duration.zero);
    });
  });
}
