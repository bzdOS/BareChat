// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Where the app's printed lines go. A plain print writes to stdout on the
/// thread that prints: on the UI thread it waits whenever the disk or the
/// reader of the pipe does, and frames wait with it. A desktop release build
/// therefore writes its lines from the I/O threads and keeps the last ones in
/// memory.
library;

import 'dart:async';
import 'dart:collection';

import 'package:barechat/barechat/app/stdout_off_thread.dart';
import 'package:flutter/foundation.dart';

const int _keptLines = 500;
final ListQueue<String> _kept = ListQueue<String>();

/// The last lines printed off the UI thread, oldest first; also those a slow
/// reader of stdout never got. They may carry room ids and addresses. The
/// inspect server's /trace serves them.
List<String> get keptOutput => _kept.toList();

/// Whether this process prints off the printing thread: a release build on a
/// desktop. Android and iOS send `print` to their system log, not to a file
/// the app waits for.
bool printsOffThread({
  required bool release,
  required TargetPlatform platform,
}) {
  final desktop =
      platform == TargetPlatform.linux ||
      platform == TargetPlatform.windows ||
      platform == TargetPlatform.macOS;
  return release && desktop;
}

/// Runs the app with [offThread] deciding where `print` and [debugPrint] go,
/// for this code, the framework's and every package's alike.
R runWithAppOutput<R>(
  R Function() body, {
  required bool offThread,
  void Function(String line) write = writeOffThread,
}) {
  if (!offThread) return body();
  void take(String line) {
    if (_kept.length == _keptLines) _kept.removeFirst();
    _kept.add(line);
    write(line);
  }

  debugPrint = (String? message, {int? wrapWidth}) {
    if (message != null) take(message);
  };
  return runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => take(line),
    ),
  );
}
