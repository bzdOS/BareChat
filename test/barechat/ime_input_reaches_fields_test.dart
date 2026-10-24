// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Does text typed into the composer actually arrive?
//
// On a phone the field is tapped, the keyboard opens, the screen moves to make
// room for it, and only then does the platform send text. That sequence has
// already killed input on this app twice, in two different ways, and from the
// outside they looked identical: a field that is focused, that looks ready,
// and that swallows everything typed into it.
//
// One way was the login screen swapping its autofill group out from under the
// focused field when the body got shorter than the keyboard left it. The other
// was a field being rebuilt under a focus node that survived, which leaves the
// field focused with no input connection at all.
//
// So the question here is not whether the composer looks right. It is whether
// the connection the tap opened is still there once the keyboard has finished
// arriving, and whether text sent through the platform's own input path — the
// same path a device shell drives — reaches the field both at rest and after a
// focus change.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Holds the MediaQueryData so the test can move the keyboard's inset the way
/// the OS does: a curve, a frame at a time, while everything else stays put.
class _KeyboardHarness extends StatefulWidget {
  const _KeyboardHarness({required this.child});

  final Widget child;

  @override
  State<_KeyboardHarness> createState() => _KeyboardHarnessState();
}

class _KeyboardHarnessState extends State<_KeyboardHarness> {
  EdgeInsets _viewInsets = EdgeInsets.zero;

  void setInsets(EdgeInsets v) => setState(() => _viewInsets = v);

  @override
  Widget build(BuildContext context) {
    return MediaQuery(
      data: MediaQueryData(size: const Size(400, 800), viewInsets: _viewInsets),
      child: MaterialApp(
        // Material rather than Scaffold on purpose, mirroring how chat_view
        // places the composer: a plain child sized to its own height.
        home: Material(child: widget.child),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The frames of a keyboard show/hide curve, as the OS reports them.
  const frames = <double>[40, 120, 200, 260, 300, 200, 100, 0];

  testWidgets(
    'text reaches the composer at rest and while the keyboard arrives',
    (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        _KeyboardHarness(
          child: BCInputBar(
            controller: controller,
            focusNode: focusNode,
            onSend: () {},
            onPickMedia: () {},
          ),
        ),
      );
      expect(tester.takeException(), isNull);

      // At rest: the tap opens the connection and typed text arrives.
      focusNode.requestFocus();
      await tester.pump();
      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason: 'a focused field must hold an input connection',
      );
      tester.testTextInput.enterText('at rest');
      await tester.pump();
      expect(
        controller.text,
        'at rest',
        reason:
            'text sent through the platform input path must reach the '
            'field: this is the path a device shell drives',
      );

      // And it must still arrive once the keyboard has finished arriving — the
      // moment this screen has twice lost the connection.
      final state = tester.state<_KeyboardHarnessState>(
        find.byType(_KeyboardHarness),
      );
      for (final v in frames) {
        state.setInsets(EdgeInsets.only(bottom: v));
        await tester.pump();
      }
      // ignore: avoid_print
      print(
        'IME composer afterKeyboard hasAnyClients='
        '${tester.testTextInput.hasAnyClients} focused=${focusNode.hasFocus} '
        'text="${controller.text}"',
      );

      expect(focusNode.hasFocus, isTrue, reason: 'the field kept the focus');
      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason:
            'and kept the connection the tap opened: a keyboard arriving '
            'is not a reason for a field to stop accepting input',
      );
      tester.testTextInput.enterText('at rest + after keyboard');
      await tester.pump();
      expect(
        controller.text,
        'at rest + after keyboard',
        reason: 'and text still arrives afterwards',
      );
    },
  );

  // A keyboard takes real height, not only an inset. The screens that killed
  // input moved their fields when the body got shorter, and a field that is
  // destroyed and rebuilt under a focus node that survived keeps its focus and
  // loses its connection — the shape a device reports as a focused field with
  // nothing behind it. So the composer is driven through THAT as well, not only
  // through the inset the first test moves.
  testWidgets('the composer keeps its input when the keyboard takes height', (
    tester,
  ) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      _KeyboardHarness(
        child: BCInputBar(
          controller: controller,
          focusNode: focusNode,
          onSend: () {},
          onPickMedia: () {},
        ),
      ),
    );
    expect(tester.takeException(), isNull);

    focusNode.requestFocus();
    await tester.pump();
    expect(tester.testTextInput.hasAnyClients, isTrue);
    tester.testTextInput.enterText('before the keyboard');
    await tester.pump();

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 260);
    await tester.pump();
    await tester.pump();
    addTearDown(tester.view.reset);

    // ignore: avoid_print
    print(
      'IME-SHRINK hasAnyClients=${tester.testTextInput.hasAnyClients} '
      'focused=${focusNode.hasFocus} text="${controller.text}"',
    );

    expect(focusNode.hasFocus, isTrue);
    expect(
      tester.testTextInput.hasAnyClients,
      isTrue,
      reason:
          'a keyboard that takes height away must not stop the composer '
          'accepting input — that crossing is what broke it elsewhere',
    );
    tester.testTextInput.enterText('after the keyboard');
    await tester.pump();
    expect(controller.text, 'after the keyboard');
  });

  testWidgets('a field that loses focus and takes it back still takes text', (
    tester,
  ) async {
    // `adb input text` is often sent without a preceding tap, into whatever
    // the screen considers focused — so the field has to recover on its own.
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      _KeyboardHarness(
        child: BCInputBar(
          controller: controller,
          focusNode: focusNode,
          onSend: () {},
          onPickMedia: () {},
        ),
      ),
    );

    focusNode.requestFocus();
    await tester.pump();
    focusNode.unfocus();
    await tester.pump();
    focusNode.requestFocus();
    await tester.pump();

    tester.testTextInput.enterText('after refocus');
    await tester.pump();
    // ignore: avoid_print
    print(
      'IME composer afterRefocus hasAnyClients='
      '${tester.testTextInput.hasAnyClients} text="${controller.text}"',
    );
    expect(controller.text, 'after refocus');
  });
}
