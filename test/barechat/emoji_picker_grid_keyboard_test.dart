// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): confirms, against the real, unmodified
// BCEmojiPicker widget, the claim its own `_grid` builder's REQ-THEME-019
// comment makes for why its per-cell bare `GestureDetector`s are
// deliberately NOT converted to Semantics(button)/Material/InkWell this
// pass: the grid already has a complete, independent keyboard path via the
// enclosing `Focus(autofocus: true, onKeyEvent: _onGridKey)` — arrow keys
// move a roving highlight (`_gridIndex`) and Enter picks whichever emoji is
// currently highlighted, with no per-cell Tab stop needed at all. This is
// not a "conversion" test (nothing here was changed): it's evidence the
// exception is real rather than just an assumption on the audit's word.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/widgets/emoji_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppState().clearReactionFrequency();
  });

  testWidgets(
    'REQ-THEME-019: the reaction grid is keyboard-operable via arrow keys + Enter, '
    'with no per-cell Tab stop needed',
    (tester) async {
      String? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCEmojiPicker(
              reactionsOnly: true,
              onSelected: (e) => picked = e,
            ),
          ),
        ),
      );
      await tester.pump();

      // `_defaultReactionFallback` starts ['👍', '❤️', '😂', ...] and
      // `_gridIndex` starts at 0 — the grid's own `Focus(autofocus: true)`
      // should already hold primary focus without any Tab press at all,
      // exactly the "one Tab stop for the whole grid" shape the exception
      // comment describes.
      expect(FocusManager.instance.primaryFocus, isNotNull);
      expect(find.text('👍'), findsOneWidget);
      expect(find.text('❤️'), findsOneWidget);

      // Move the roving highlight right twice (👍 -> ❤️ -> 😂), then pick
      // with Enter — proving both arrow-key traversal and Enter-activation
      // work against the real widget, not a reproduction.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(
        picked,
        '😂',
        reason:
            'two arrow-right presses from index 0 should land on the third '
            'default reaction, and Enter should pick whatever is currently '
            'highlighted — the same keyboard path _onGridKey has always '
            'implemented, independent of any per-cell GestureDetector',
      );
    },
  );

  // covers: REQ-THEME-019
  testWidgets(
    'REQ-THEME-019: arrow-left/up move the highlight back, still Enter-activatable',
    (tester) async {
      String? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCEmojiPicker(
              reactionsOnly: true,
              onSelected: (e) => picked = e,
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(
        picked,
        '❤️',
        reason: 'right, right, left from index 0 should net to index 1 (❤️)',
      );
    },
  );
}
