// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:flutter/foundation.dart';

/// purpose: A startup trace for finding where a launch stops. Every step of
/// start-up calls [diagTrace] with a short marker (`A2 backend.init done`);
/// the line goes to the debug console and, once [diagTraceDir] is known, is
/// appended to `startup-trace.txt` there, so a run on a phone or in a sandboxed
/// macOS app can be read back from its container after the app hung on the
/// splash screen.
///
/// On in debug builds. A release or profile build records nothing unless it is
/// built with `--dart-define=BARECHAT_STARTUP_TRACE=true`, so a shipped app
/// never writes the file. This is the trace of start-up only; what the UI
/// isolate waits on after that is `PerfTrace` (lib/barechat/perf_trace.dart).
const bool _kStartupTraceBuild = bool.fromEnvironment('BARECHAT_STARTUP_TRACE');

/// Whether [diagTrace] records anything. A variable so a test can switch it.
@visibleForTesting
bool diagTraceEnabled = kDebugMode || _kStartupTraceBuild;

/// Where `startup-trace.txt` is written; set once the documents directory is
/// known. Lines traced before that are held and written out at the first
/// call after it.
String? diagTraceDir;

/// Lines held until [diagTraceDir] is set. Capped: if the directory is never
/// found, start-up does not grow a list for ever.
final List<String> _pending = <String>[];
const int _maxPending = 200;

/// purpose: Runs [body] between a `<label> start` and a `<label> done ms=N`
/// trace line (`failed ms=N` if it throws), so the time a step takes is in
/// the startup trace. Measurement only; it changes nothing about [body].
Future<T> diagTraced<T>(String label, Future<T> Function() body) async {
  final sw = Stopwatch()..start();
  diagTrace('$label start');
  try {
    final r = await body();
    diagTrace('$label done ms=${sw.elapsedMilliseconds}');
    return r;
  } catch (_) {
    diagTrace('$label failed ms=${sw.elapsedMilliseconds}');
    rethrow;
  }
}

void diagTrace(String m) {
  if (!diagTraceEnabled) return;
  final line = '${DateTime.now().toIso8601String()} $m';
  debugPrint('DIAG $line');
  final d = diagTraceDir;
  if (d == null) {
    if (_pending.length < _maxPending) _pending.add(line);
    return;
  }
  try {
    final f = File('$d/startup-trace.txt');
    if (_pending.isNotEmpty) {
      f.writeAsStringSync(
        '${_pending.join('\n')}\n',
        mode: FileMode.append,
        flush: true,
      );
      _pending.clear();
    }
    f.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
  } catch (_) {
    // A trace must never be the reason start-up fails.
  }
}
