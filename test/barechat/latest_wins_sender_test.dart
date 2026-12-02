// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:barechat/barechat/domain/latest_wins_sender.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a lone send makes one call with its value', () async {
    final sender = LatestWinsSender<String>();
    final sent = <String>[];
    await sender.send('!r', 'e1', (v) async => sent.add(v));
    expect(sent, ['e1']);
    expect(sender.isRunning('!r'), isFalse);
  });

  test('a burst while a call runs becomes that call plus the newest value', () async {
    final sender = LatestWinsSender<String>();
    final sent = <String>[];
    final gate = Completer<void>();
    Future<void> call(String v) async {
      sent.add(v);
      if (v == 'e1') await gate.future; // the slow server
    }

    final first = sender.send('!r', 'e1', call);
    expect(sender.isRunning('!r'), isTrue);
    // Three more arrive while e1 is still out: each returns at once.
    await sender.send('!r', 'e2', call);
    await sender.send('!r', 'e3', call);
    await sender.send('!r', 'e4', call);
    expect(sent, ['e1']);

    gate.complete();
    await first;
    expect(sent, ['e1', 'e4'], reason: 'e2 and e3 were superseded');
    expect(sender.isRunning('!r'), isFalse);
  });

  test('keys do not wait for each other', () async {
    final sender = LatestWinsSender<String>();
    final sent = <String>[];
    final gate = Completer<void>();
    final slow = sender.send('!a', 'a1', (v) async {
      sent.add(v);
      await gate.future;
    });
    await sender.send('!b', 'b1', (v) async => sent.add(v));
    expect(sent, ['a1', 'b1']);
    gate.complete();
    await slow;
  });

  test('a failing call ends the chain, rethrows, and the key is free again', () async {
    final sender = LatestWinsSender<String>();
    final gate = Completer<void>();
    final first = sender.send('!r', 'e1', (v) async {
      await gate.future;
      throw StateError('server unreachable');
    });
    await sender.send('!r', 'e2', (v) async {});
    gate.complete();
    await expectLater(first, throwsStateError);
    expect(sender.isRunning('!r'), isFalse);

    final sent = <String>[];
    await sender.send('!r', 'e3', (v) async => sent.add(v));
    expect(sent, ['e3']);
  });
}
