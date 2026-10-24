// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What the focus trace prints, and how many lines a tap is worth.
//
// The Android symptom is a keyboard that opens and is then torn down a couple
// of hundred milliseconds later, with nothing in the release logcat naming the
// method that did it. This test is the tracer's own contract, and the tests
// themselves are the arbiter of what the tracer really prints: the FIRST focus
// in a fresh tree prints THREE (the framework's scope chain first, the field
// last); a tap into a DIFFERENT field once the tree already holds focus prints
// ONE (the field alone, as on a running app); a tap into the field that already
// holds focus prints NONE; and a node without a [FocusNode.debugLabel] prints
// as `unlabelled`. Neither count is a guess.
//
// It runs without a device on purpose. The same tracer is what a debug build
// prints into logcat on a phone; here it is captured in-process, so the shape
// of the output is pinned where it can be re-checked in a second, and the
// on-device reading is a comparison against these lines rather than a guess.
import 'package:barechat/barechat/features/focus_trace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> printed;

  setUp(() {
    printed = <String>[];
    // The tracer is pinned to debug builds; this test asserts that pinning
    // rather than working around it, so a release-only regression here would
    // fail here too.
    expect(kDebugMode, isTrue, reason: 'this test asserts the debug gate');
    // Reset FIRST: it clears the sink, so installing the sink before it would
    // silently drop the very lines this test reads.
    FocusTrace.resetForTest();
    FocusTrace.testSink = printed.add;
  });

  tearDown(FocusTrace.resetForTest);

  Future<void> pumpTwoFields(WidgetTester tester) async {
    FocusTrace.install();
    final first = FocusNode(debugLabel: 'login_username_field');
    final second = FocusNode(debugLabel: 'login_password_field');
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(
                focusNode: first,
                decoration: const InputDecoration(labelText: 'user'),
              ),
              TextField(
                focusNode: second,
                decoration: const InputDecoration(labelText: 'pass'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  testWidgets(
    'a tap into an unfocused field prints three lines, the field last',
    (tester) async {
      await pumpTwoFields(tester);

      await tester.tap(find.byType(TextField).first);
      await tester.pump();

      // Measured, not assumed: a tap into an unfocused field produces THREE
      // notifications — the framework's own scope chain first (Root Focus Scope,
      // then the modal scope), then the field's node last.
      final lines = printed.where((l) => l.startsWith('focusTrace')).toList();
      expect(lines.length, 3, reason: 'got: $printed');
      expect(
        lines.last,
        contains('node=login_username_field'),
        reason:
            'the LAST line of the burst is the field — that is the one a '
            'reader needs, and it has to name the node: $printed',
      );
      // Printed for the record, because the on-device reading is compared
      // against exactly these shapes.
      for (final line in printed.where((l) => l.startsWith('focusTrace'))) {
        // ignore: avoid_print
        print('TRACE-SHAPE $line');
      }
    },
  );

  testWidgets(
    'a tap into a field after the tree already has focus prints one line',
    (tester) async {
      // Reconciled against the device (android, 07:20): on a running app a tap
      // into an unfocused field prints ONE line. The three-line burst is what the
      // VERY FIRST focus in a fresh tree produces — the framework's own scope
      // chain is notified on the way in. This test pins both halves so the
      // contract is not a guess: first focus reports the chain, later focus
      // reports the field alone.
      await pumpTwoFields(tester);

      // First focus: the chain plus the field.
      await tester.tap(find.byType(TextField).first);
      await tester.pump();
      expect(
        printed.where((l) => l.startsWith('focusTrace')).length,
        3,
        reason:
            'the first focus in a fresh tree also reports the scope '
            'chain — got: $printed',
      );
      printed.clear();

      // Second focus, same tree: the field alone.
      await tester.tap(find.byType(TextField).last);
      await tester.pump();

      final lines = printed.where((l) => l.startsWith('focusTrace')).toList();
      expect(
        lines.length,
        1,
        reason:
            'once something in the tree holds focus, a tap into another '
            'field is ONE notification — this is what the device shows: '
            '$lines',
      );
      expect(lines.single, contains('node=login_password_field'));
    },
  );

  testWidgets('a tap into the field that already has focus prints nothing', (
    tester,
  ) async {
    await pumpTwoFields(tester);

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    printed.clear();

    await tester.tap(find.byType(TextField).first);
    await tester.pump();

    // Measured: nothing at all. The listener fires when the focus MANAGER's
    // state is updated, and a tap into the field that already holds focus
    // updates nothing — so silence here means "no focus change", which is a
    // reading in its own right and must not be mistaken for a dead tracer.
    expect(
      printed.where((l) => l.startsWith('focusTrace')),
      isEmpty,
      reason: 'got: $printed',
    );
  });

  testWidgets(
    'a node without a debugLabel prints as unlabelled, not as nothing',
    (tester) async {
      FocusTrace.install();
      final anonymous = FocusNode();
      addTearDown(anonymous.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: TextField(focusNode: anonymous)),
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pump();

      final lines = printed.where((l) => l.startsWith('focusTrace')).toList();
      expect(lines, isNotEmpty);
      expect(
        lines.any((l) => l.contains('node=unlabelled')),
        isTrue,
        reason:
            'an unnamed node must still produce a line, or a trace with '
            'silent gaps is indistinguishable from a tracer that is off: '
            '$lines',
      );
    },
  );
}
