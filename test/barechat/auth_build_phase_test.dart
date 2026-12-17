// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// the 30 s answer deadline must not include the SDK client build.
// A fake clock advances 1 s per poll, so "40 s of build" takes 40 polls.
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DateTime Function() fakeClock(DateTime t0, void Function() onPoll) {
    return () => t0.add(Duration(seconds: _ticks));
  }

  test('a client build longer than 30 s does not time the login out', () async {
    var polls = 0;
    _ticks = 0;
    Future<Map<String, dynamic>> poll() async {
      polls++;
      _ticks++; // 1 s per poll
      if (polls <= 40) return <String, dynamic>{}; // building, 40 s
      if (polls <= 42) return <String, dynamic>{'phase': 'request'};
      return <String, dynamic>{'ok': true};
    }

    await pollUntilSettled(poll, 'Login',
        buildTimeout: authBuildTimeout,
        interval: const Duration(milliseconds: 1),
        now: fakeClock(DateTime(2026), () {}));
    expect(polls, 43);
  });

  test('no answer after the request started still times out at 30 s', () async {
    _ticks = 0;
    var polls = 0;
    Future<Map<String, dynamic>> poll() async {
      polls++;
      _ticks++;
      return polls <= 10 ? <String, dynamic>{} : <String, dynamic>{'phase': 'request'};
    }

    await expectLater(
      pollUntilSettled(poll, 'Login',
          buildTimeout: authBuildTimeout,
          interval: const Duration(milliseconds: 1),
          now: fakeClock(DateTime(2026), () {})),
      throwsA(predicate<Object>((e) => e.toString().contains('timed out after 30s'))),
    );
    expect(polls, greaterThan(30));
    expect(polls, lessThan(45));
  });

  test('a setup that never finishes says client setup took too long at 90 s', () async {
    _ticks = 0;
    Future<Map<String, dynamic>> poll() async {
      _ticks++;
      return <String, dynamic>{};
    }

    await expectLater(
      pollUntilSettled(poll, 'Login',
          buildTimeout: authBuildTimeout,
          interval: const Duration(milliseconds: 1),
          now: fakeClock(DateTime(2026), () {})),
      throwsA(predicate<Object>((e) => e.toString().contains('Login timed out: client setup took too long (90s)'))),
    );
    expect(_ticks, inInclusiveRange(90, 92));
  });

  // The loop tests above call pollUntilSettled directly and cannot see what
  // _awaitAuth hands it. This one goes through _awaitAuth: a 60 s client build
  // (past the 30 s answer limit, inside the 90 s build budget) must not time out.
  test('_awaitAuth gives the client build the 90 s budget', () async {
    _ticks = 0;
    var polls = 0;
    Future<Map<String, dynamic>> poll() async {
      polls++;
      _ticks++;
      if (polls <= 60) return <String, dynamic>{};
      if (polls <= 62) return <String, dynamic>{'phase': 'request'};
      return <String, dynamic>{'ok': true};
    }

    final backend = RustSdkBackend();
    await backend.awaitAuthForTest('Login',
        poll: poll, now: fakeClock(DateTime(2026), () {}));
    expect(polls, 63);
  });
}

int _ticks = 0;
