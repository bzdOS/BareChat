// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Lines to stdout without the printing thread waiting for them. The bytes go
/// through `stdout.nonBlocking`, which hands each write to the VM's I/O
/// threads. Pure Dart: a test runs it in a process of its own.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

/// Lines that may wait for a slow reader. Further ones are not written, so
/// that a reader that stopped does not make the app grow.
const int kWaitingLines = 500;

final ListQueue<String> _waiting = ListQueue<String>();
IOSink? _out;
bool _writing = false;
bool _broken = false;

/// Queues [line] and returns at once. Lines are written in the order given.
void writeOffThread(String line) {
  if (_broken || _waiting.length >= kWaitingLines) return;
  _waiting.add(line);
  if (!_writing) {
    _writing = true;
    Zone.root.run(_drain);
  }
}

Future<void> _drain() async {
  try {
    var out = _out;
    if (out == null) {
      out = _out = stdout.nonBlocking;
      unawaited(out.done.then<void>((_) {}, onError: (Object _) => _stop()));
    }
    while (!_broken && _waiting.isNotEmpty) {
      final text = '${_waiting.join('\n')}\n';
      _waiting.clear();
      out.add(utf8.encode(text));
      await out.flush();
    }
  } catch (_) {
    // No console (Windows) or a closed pipe: nothing reads these lines.
    _stop();
  } finally {
    _writing = false;
  }
}

void _stop() {
  _broken = true;
  _waiting.clear();
}
