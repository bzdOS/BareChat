// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Typing in the chat composer on Android: tapping the field showed the
// keyboard and ~1 s later the app hid it again. The keyboard shrinks the
// window (viewInsets.bottom goes 0 -> N); KeyboardCappedComposer used to
// return its child bare at 0 and wrapped in a ConstrainedBox above 0, which
// moved the composer to a different element-tree slot, so its TextField was
// disposed and rebuilt and the old text input connection was closed (the
// platform then hid the keyboard). This test drives the real wrapper with the
// real inset mechanism and watches the platform text-input channel.

import 'package:barechat/barechat/ui/widgets/keyboard_capped_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Harness extends StatelessWidget {
  final FocusNode focus;
  final bool useCap;
  const _Harness({required this.focus, required this.useCap});

  @override
  Widget build(BuildContext context) {
    // Read ABOVE the Scaffold, exactly as chat_view.dart does.
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final h = MediaQuery.sizeOf(context).height;
    final field = Container(
      margin: const EdgeInsets.symmetric(horizontal: 8),
      child: TextField(key: const ValueKey('field'), focusNode: focus),
    );
    return Scaffold(
      body: Column(
        children: [
          const Expanded(child: SizedBox.expand()),
          if (useCap)
            KeyboardCappedComposer(
              keyboardInset: inset,
              screenHeight: h,
              child: field,
            )
          else
            field,
        ],
      ),
    );
  }
}

void main() {
  testWidgets('composer keeps focus and its input connection when the '
      'keyboard opens (viewInsets.bottom 0 -> 300dp)', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        calls.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.textInput,
        null,
      ),
    );
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(home: _Harness(focus: focus, useCap: true)),
    );

    await tester.tap(find.byKey(const ValueKey('field')));
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(calls, contains('TextInput.show'));
    final stateBefore = tester.state(find.byType(EditableText));
    calls.clear();

    // The keyboard comes up and the window shrinks, in several frames.
    final dpr = tester.view.devicePixelRatio;
    addTearDown(tester.view.resetViewInsets);
    for (final px in [100.0, 200.0, 300.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: px * dpr);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();

    expect(focus.hasFocus, isTrue, reason: 'composer lost focus');
    expect(
      identical(tester.state(find.byType(EditableText)), stateBefore),
      isTrue,
      reason: 'the TextField was re-created (new element subtree)',
    );
    expect(calls, isNot(contains('TextInput.clearClient')));
    expect(calls, isNot(contains('TextInput.hide')));
    // (testTextInput.isVisible is unusable here: this test's own channel
    // mock replaces the one TestTextInput registers.)

    // And back down.
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(calls, isNot(contains('TextInput.clearClient')));
  });

  testWidgets('control: an un-wrapped field keeps focus under the same inset', (
    tester,
  ) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(home: _Harness(focus: focus, useCap: false)),
    );
    await tester.tap(find.byKey(const ValueKey('field')));
    await tester.pump();
    final stateBefore = tester.state(find.byType(EditableText));
    addTearDown(tester.view.resetViewInsets);
    tester.view.viewInsets = FakeViewPadding(
      bottom: 300 * tester.view.devicePixelRatio,
    );
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(
      identical(tester.state(find.byType(EditableText)), stateBefore),
      isTrue,
    );
    expect(tester.testTextInput.isVisible, isTrue);
  });
}
