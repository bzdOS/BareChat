// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-002: "press ESC; picker closes and focus returns to message
// input" was only true on the Enter/tap-to-select path (onSelected called
// _focusNode.requestFocus() itself). ESC (BCEmojiPicker._onGridKey just
// calls Navigator.maybePop) and tapping outside the sheet to dismiss it
// both skipped that entirely, since chat_view.dart's _showEmojiPicker had
// no `.then()`/`.whenComplete()` on the showModalBottomSheet call.
//
// This reproduces the exact pattern chat_view.dart._showEmojiPicker now
// uses (a composer TextField+FocusNode, and a real BCEmojiPicker opened via
// showModalBottomSheet with a `.then((_) => focusNode.requestFocus())`
// after it) without needing to stand up the full BCChatView/backend, and
// drives real ESC/ArrowKey/Enter key events through the real widget.
import 'package:barechat/barechat/ui/widgets/emoji_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Harness extends StatefulWidget {
  const _Harness();
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final _focusNode = FocusNode();
  String? lastSelected;

  void _open() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => BCEmojiPicker(
        onSelected: (emoji) {
          Navigator.pop(ctx);
          lastSelected = emoji;
          _focusNode.requestFocus();
        },
      ),
    ).then((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          TextField(focusNode: _focusNode, autofocus: false),
          ElevatedButton(onPressed: _open, child: const Text('open picker')),
        ],
      ),
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // covers: REQ-EMOJI-002
  testWidgets(
    'REQ-EMOJI-002: ESC closes the picker and returns focus to the composer',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Harness()));

      final composerFocus = tester
          .state<_HarnessState>(find.byType(_Harness))
          ._focusNode;
      composerFocus.requestFocus();
      await tester.pump();
      expect(composerFocus.hasFocus, isTrue);

      await tester.tap(find.text('open picker'));
      await tester.pumpAndSettle();

      expect(find.byType(BCEmojiPicker), findsOneWidget);
      expect(composerFocus.hasFocus, isFalse);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.byType(BCEmojiPicker), findsNothing);
      expect(
        composerFocus.hasFocus,
        isTrue,
        reason:
            'ESC must return focus to the message input, same as Enter-to-select does',
      );
    },
  );

  // covers: REQ-EMOJI-002
  // covers: REQ-EMOJI-018 C2
  testWidgets(
    'REQ-EMOJI-002: selecting an emoji still closes the picker and refocuses (regression check)',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Harness()));
      final state = tester.state<_HarnessState>(find.byType(_Harness));
      final composerFocus = state._focusNode;

      await tester.tap(find.text('open picker'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).last, 'fire');
      await tester.pump();
      await tester.tap(find.text('🔥').first);
      await tester.pumpAndSettle();

      expect(find.byType(BCEmojiPicker), findsNothing);
      expect(state.lastSelected, '🔥');
      expect(composerFocus.hasFocus, isTrue);
    },
  );

  // covers: REQ-EMOJI-002
  testWidgets(
    'REQ-EMOJI-002: tapping outside the sheet to dismiss also returns focus',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Harness()));
      final composerFocus = tester
          .state<_HarnessState>(find.byType(_Harness))
          ._focusNode;

      await tester.tap(find.text('open picker'));
      await tester.pumpAndSettle();
      expect(find.byType(BCEmojiPicker), findsOneWidget);

      // Tap the scrim above the sheet to dismiss it without selecting.
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();

      expect(find.byType(BCEmojiPicker), findsNothing);
      expect(composerFocus.hasFocus, isTrue);
    },
  );
}
