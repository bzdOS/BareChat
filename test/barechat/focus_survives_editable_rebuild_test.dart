// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A field can be focused, keep its focus node, and still have no keyboard.
//
// This is the one state that matches every reading the device gave us: the
// field reports itself focused, the window is focused, the platform serves NO
// input connection, and the IME went away on its own a couple of hundred
// milliseconds after it appeared. Nothing in our code steals focus and nothing
// flips a field read-only, so the remaining framework path is a field whose
// EditableText is destroyed and rebuilt while the focus NODE — which belongs
// to the surrounding State, not to the EditableText — survives.
//
// That is reproducible here without a device, and the mechanism is worth
// naming precisely:
//
//   * disposing the EditableText closes its input connection, and the platform
//     answers by hiding the keyboard;
//   * the replacement EditableText attaches a focus listener to the SAME node,
//     but the node already holds primary focus, so NO focus-change event ever
//     arrives and the connection is never re-opened.
//
// The result is a field that looks focused and cannot type — which is the
// symptom, produced by a mechanism rather than guessed at.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'rebuilding the field under a surviving focus node loses the keyboard',
    (tester) async {
      final node = FocusNode(debugLabel: 'field');
      addTearDown(node.dispose);
      var keyGeneration = 0;

      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return TextField(
                  // A new key per generation: the old EditableText is destroyed
                  // and a new one takes its place, while `node` is untouched.
                  key: ValueKey<int>(keyGeneration),
                  focusNode: node,
                );
              },
            ),
          ),
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason: 'the tap must open a connection to begin with',
      );
      expect(node.hasFocus, isTrue);

      rebuild(() => keyGeneration++);
      await tester.pump();

      expect(
        node.hasFocus,
        isTrue,
        reason:
            'the focus node belongs to the State above and survives the '
            'rebuild — which is exactly why the field still LOOKS focused',
      );
      expect(
        tester.testTextInput.hasAnyClients,
        isFalse,
        reason:
            'and yet nothing can type into it: the connection went with '
            'the old EditableText and no focus-change event ever arrives to '
            'open a new one. This is the device symptom, produced here.',
      );
    },
  );

  testWidgets(
    'a fresh field with the same focus node opens its own connection',
    (tester) async {
      final node = FocusNode(debugLabel: 'field');
      addTearDown(node.dispose);
      var keyGeneration = 0;

      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return TextField(
                  key: ValueKey<int>(keyGeneration),
                  focusNode: node,
                );
              },
            ),
          ),
        ),
      );

      // Focus first, THEN rebuild — the order matters and is the whole point.
      node.requestFocus();
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isTrue);

      rebuild(() => keyGeneration++);
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isFalse);

      // Re-focusing the same node is what recovers it: the event that opens the
      // connection is a focus CHANGE, and the node has to change to produce one.
      node.unfocus();
      await tester.pump();
      node.requestFocus();
      await tester.pump();

      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason:
            'unfocus+refocus is the cheapest way back, and it is also the '
            'shape of the fix if the app cannot avoid rebuilding the field',
      );
    },
  );
}
