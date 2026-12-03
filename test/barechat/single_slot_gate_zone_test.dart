// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A gate that is built in one zone (the app's root zone, or a test's setup)
// and used from another must still start the operation in the caller's zone:
// otherwise a caller under a fake clock waits on a future that only a real
// event-loop turn can complete, and the chat view sits on its loading
// spinner, so a test that settles the UI never finishes.
import 'dart:async';

import 'package:barechat/barechat/backend/single_slot_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final gate = SingleSlotGate();

  testWidgets('an idle gate built outside the test zone runs its operation '
      'under the test clock without a real event-loop turn', (tester) async {
    var done = false;
    unawaited(gate.run(() async => 1).then((_) => done = true));
    await tester.pump();
    expect(done, isTrue);
  });

  testWidgets('queued operations still run strictly one after the other',
      (tester) async {
    final order = <String>[];
    Future<void> job(String n) async {
      order.add('$n start');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      order.add('$n end');
    }

    final g = SingleSlotGate();
    final f1 = g.run(() => job('a'));
    final f2 = g.run(() => job('b'));
    await tester.pump(const Duration(milliseconds: 50));
    await f1;
    await f2;
    expect(order, ['a start', 'a end', 'b start', 'b end']);
  });

  testWidgets('a failing operation does not block the next one',
      (tester) async {
    final g = SingleSlotGate();
    final bad = g.run<int>(() async => throw StateError('x'));
    final good = g.run(() async => 2);
    await tester.pump();
    await expectLater(bad, throwsStateError);
    expect(await good, 2);
  });
}
