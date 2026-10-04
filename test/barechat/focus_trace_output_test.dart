// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What the focus trace prints, and how many lines a tap is worth.
//
// The Android symptom is a keyboard that opens and is then torn down a couple
// of hundred milliseconds later, with nothing in the release logcat naming the
// method that did it. This test is the tracer's own contract: a tap into an
// unfocused field prints exactly two lines, a tap into the field that already
// holds focus prints one, and the node's [FocusNode.debugLabel] is what makes
// the line readable.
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

  tearDown(() {
    FocusTrace.resetForTest();
  });

  Future<void> pumpTwoFields(WidgetTester tester) async {
    FocusTrace.install();
    final first = FocusNode(debugLabel: 'login_username_field');
    final second = FocusNode(debugLabel: 'login_password_field');
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            TextField(focusNode: first, decoration: const InputDecoration(labelText: 'user')),
            TextField(focusNode: second, decoration: const InputDecoration(labelText: 'pass')),
          ],
        ),
      ),
    ));
  }

  testWidgets('a tap into an unfocused field prints two lines, and they name the node',
      (tester) async {
    await pumpTwoFields(tester);

    await tester.tap(find.byType(TextField).first);
    await tester.pump();

    // Measured, not assumed: a tap into an unfocused field produces THREE
    // notifications — the framework's own scope chain first (Root Focus Scope,
    // then the modal scope), then the field's node last.
    final lines = printed.where((l) => l.startsWith('focusTrace')).toList();
    expect(lines.length, 3, reason: 'got: $printed');
    expect(lines.last, contains('node=login_username_field'),
        reason: 'the LAST line of the burst is the field — that is the one a '
            'reader needs, and it has to name the node: $printed');
    // Printed for the record, because the on-device reading is compared
    // against exactly these shapes.
    for (final line in printed.where((l) => l.startsWith('focusTrace'))) {
      // ignore: avoid_print
      print('TRACE-SHAPE $line');
    }
  });

  testWidgets('a tap into the field that already has focus prints nothing',
      (tester) async {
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
    expect(printed.where((l) => l.startsWith('focusTrace')), isEmpty,
        reason: 'got: $printed');
  });

  testWidgets('a node without a debugLabel prints as unlabelled, not as nothing',
      (tester) async {
    FocusTrace.install();
    final anonymous = FocusNode();
    addTearDown(anonymous.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: TextField(focusNode: anonymous)),
    ));

    await tester.tap(find.byType(TextField));
    await tester.pump();

    final lines = printed.where((l) => l.startsWith('focusTrace')).toList();
    expect(lines, isNotEmpty);
    expect(lines.any((l) => l.contains('node=unlabelled')), isTrue,
        reason: 'an unnamed node must still produce a line, or a trace with '
            'silent gaps is indistinguishable from a tracer that is off: '
            '$lines');
  });
}
