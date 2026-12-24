// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Where the app's printed lines go. A write to stdout is synchronous on the
/// thread that prints: on the UI thread it waits whenever the disk or the
/// reader of the pipe does, and frames wait with it. A desktop release build
/// therefore keeps its lines in memory and writes none, unless asked to.
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

/// Set to `1` to have a desktop release build print to stdout again.
const String kStdoutLogEnv = 'BARECHAT_STDOUT_LOG';

/// Each of these asks for a trace that is read from stdout.
const List<String> _asking = <String>[
  kStdoutLogEnv,
  'BARECHAT_INPUT_TRACE',
  'BARECHAT_SEMANTICS_TRACE',
  'BARECHAT_DEBUG_OPEN',
];

const int _keptLines = 500;
final ListQueue<String> _kept = ListQueue<String>();

/// The last lines a quiet build did not print, oldest first. In memory only:
/// they may carry room ids and addresses. The inspect server's /trace serves
/// them.
List<String> get keptOutput => _kept.toList();

void _keep(String line) {
  if (_kept.length == _keptLines) _kept.removeFirst();
  _kept.add(line);
}

/// Whether this process keeps its lines off stdout: a release build on a
/// desktop that nobody asked to print. Android and iOS send `print` to their
/// system log, not to a file the app waits for.
bool keepsOffStdout({
  required bool release,
  required TargetPlatform platform,
  required Map<String, String> environment,
}) {
  final desktop =
      platform == TargetPlatform.linux ||
      platform == TargetPlatform.windows ||
      platform == TargetPlatform.macOS;
  final asked = _asking.any((name) {
    final value = environment[name];
    return value != null && value.isNotEmpty && value != '0';
  });
  return release && desktop && !asked;
}

/// Runs the app with [quiet] deciding where `print` and [debugPrint] go, for
/// this code, the framework's and every package's alike.
R runWithAppOutput<R>(R Function() body, {required bool quiet}) {
  if (!quiet) return body();
  debugPrint = (String? message, {int? wrapWidth}) {
    if (message != null) _keep(message);
  };
  return runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => _keep(line),
    ),
  );
}
