// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_AI_HEADER
// Waiting in widget tests for work that fake async does not run: the core, an
// isolate, a socket, a deferred locale library.
// END_AI_HEADER
import 'package:flutter_test/flutter_test.dart';

/// purpose: wait for a state, never for a number of rounds: how long real work
/// takes depends on the load of the machine.
/// intent: alternate real time and frames until [done] holds. A state that
/// never comes ends in the timeout of testWidgets itself.
Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
  while (!done()) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
}
