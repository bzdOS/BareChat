// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/mocks/settle_io.dart
// purpose: Lets a widget test wait for code that does asynchronous file IO.
// intent: such futures complete on the real event loop, which pumpAndSettle
//   alone never runs.
// END_AI_HEADER

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

extension SettleIo on WidgetTester {
  /// Alternates real event loop turns and frames until no spinner is left
  /// (at least 20 turns: the page keeps its old content while it re-reads),
  /// then settles. The frames advance the clock: localizations load first.
  Future<void> settleIo() async {
    for (var i = 0; i < 400; i++) {
      await runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await pump(const Duration(milliseconds: 50));
      if (i >= 20 && find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        break;
      }
    }
    await pumpAndSettle();
  }
}
