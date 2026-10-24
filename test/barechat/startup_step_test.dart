// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:barechat/barechat/startup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('startupStep', () {
    // Green only after startupStep exists; on clean master e2137ec1 this
    // file does not compile (undefined `startupStep`) — red as a compile
    // failure.
    test(
      'times out instead of waiting forever for a non-responding backend',
      () async {
        final never = Completer<void>();
        await expectLater(
          startupStep(
            () => never.future,
            timeout: const Duration(milliseconds: 100),
          ),
          throwsA(isA<TimeoutException>()),
        );
        never.complete();
      },
    );
  test('returns the value when body completes inside the timeout', () async {
    expect(
      await startupStep(
        () async => 'ok',
        timeout: const Duration(milliseconds: 100),
      ),
      'ok',
    );
  });

  });
}
