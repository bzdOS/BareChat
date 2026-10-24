// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A login that waits forever is the same shape as a login that is slow.
//
// The authentication wait asks the native core every 100 ms for an answer and
// used to do so without any bound: no timeout, no attempt cap, no cancellation.
// The screen that owns the wait holds a spinner for exactly as long, so when
// the core kept answering "not yet" — or simply never got that far — the user
// saw a login that never finished and no error anywhere: nothing thrown, and
// nothing written to any log, because the answer path logs nothing at all.
//
// That silence is what a screenshot cannot tell apart from a slow homeserver,
// and what a log with no network error in it cannot tell apart from a healthy
// one. Both readings were open until the wait was given a bound and a name.
//
// So this is a test about time: given a poll that never produces an answer, the
// wait must END, and it must say which step gave up.
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an answer that never arrives ends the wait and names the step', () async {
    var polls = 0;
    // A core that keeps saying "not yet" — the shape of a request that never
    // completed. Every poll succeeds, none of them answers.
    Future<Map<String, dynamic>> neverAnswers() async {
      polls++;
      return <String, dynamic>{};
    }

    await expectLater(
      pollUntilSettled(
        neverAnswers,
        'Login',
        timeout: const Duration(milliseconds: 300),
        interval: const Duration(milliseconds: 20),
      ),
      throwsA(
        allOf(
          isA<Exception>(),
          predicate<Object>(
            (e) =>
                e.toString().contains('Login') &&
                e.toString().contains('timed out'),
            'the message must name the step that gave up and say it ran out of '
            'time rather than failed',
          ),
        ),
      ),
    );
    expect(
      polls,
      greaterThan(1),
      reason:
          'it has to keep asking while it waits — giving up on the first '
          'empty answer would break every answer that takes a moment',
    );
  });

  test('an answer that arrives is returned, not waited out', () async {
    var polls = 0;
    Future<Map<String, dynamic>> answersLate() async {
      polls++;
      if (polls < 3) return <String, dynamic>{};
      return <String, dynamic>{'user_id': '@alice:example.org'};
    }

    var settled = false;
    await pollUntilSettled(
      answersLate,
      'Login',
      timeout: const Duration(seconds: 5),
      interval: const Duration(milliseconds: 10),
    ).then((_) => settled = true);

    expect(settled, isTrue, reason: 'the wait must end when the answer lands');
    expect(polls, 3, reason: 'and it must not have given up early');
  });

  test('an error answer is reported as an error, not as a timeout', () async {
    await expectLater(
      pollUntilSettled(
        () async => <String, dynamic>{'error': 'M_FORBIDDEN'},
        'Login',
        timeout: const Duration(seconds: 5),
      ),
      throwsA(
        allOf(
          isA<Exception>(),
          predicate<Object>(
            (e) => e.toString().contains('M_FORBIDDEN'),
            'the server said why, and that must survive',
          ),
        ),
      ),
    );
  });
}
