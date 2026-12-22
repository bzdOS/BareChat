// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// purpose: The UI stall probe reports the longest stretch in which the isolate
//   ran nothing, once per window.
// END_AI_HEADER

import 'dart:convert';

import 'package:barechat/barechat/perf_trace.dart';
import 'package:flutter_test/flutter_test.dart';

List<Map<String, dynamic>> _stalls() => [
  for (final line in PerfTrace.recentLines)
    if (line.contains('_stall')) jsonDecode(line) as Map<String, dynamic>,
];

void _busy(int ms) {
  final watch = Stopwatch()..start();
  while (watch.elapsedMilliseconds < ms) {}
}

void main() {
  test('a blocked isolate is reported with the length of the block', () async {
    PerfTrace.watchStallsUnstarted = true;
    addTearDown(() => PerfTrace.watchStallsUnstarted = false);

    final close = PerfTrace.watchStall('probe');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    _busy(120);
    close(const Duration(milliseconds: 40));
    await Future<void>.delayed(const Duration(milliseconds: 100));

    final got = _stalls();
    expect(got.single['call'], 'probe_stall');
    expect(got.single['ms'], greaterThanOrEqualTo(110));
  });

  test('a trace that is not running watches nothing', () async {
    final before = _stalls().length;
    PerfTrace.watchStall('idle')(Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(_stalls().length, before);
  });
}
