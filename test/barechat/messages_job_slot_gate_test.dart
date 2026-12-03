// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/backend/single_slot_gate.dart';
import 'package:flutter_test/flutter_test.dart';

/// Model of the native core's job table for history reads: ONE slot named
/// `messages`. Starting a job replaces the slot (the earlier job is aborted,
/// as `spawn_async_job` does); polling returns whatever the slot holds once
/// it is ready.
class _OneSlotCore {
  String? _room;
  int _readyIn = 0;

  void start(String room, {int ticks = 3}) {
    _room = room;
    _readyIn = ticks;
  }

  String? poll() {
    if (_room == null) return null;
    if (_readyIn > 0) {
      _readyIn--;
      return null;
    }
    return _room;
  }
}

/// Same start + poll sequence as `RustSdkBackend._getMessagesOnce`.
Future<String> _read(_OneSlotCore core, String room) async {
  core.start(room);
  for (var i = 0; i < 100; i++) {
    final r = core.poll();
    if (r != null) return r;
    await Future<void>.delayed(Duration.zero);
  }
  throw StateError('timed out');
}

void main() {
  test('control: without the gate an overlapping read returns another room', () async {
    final core = _OneSlotCore();
    // The open chat's read, then the chat-list preview read for another room
    // started while the first is still pending.
    final chat = _read(core, '!room_open');
    final preview = _read(core, '!room_old');
    expect(await chat, '!room_old', reason: 'the instrument must show the swap');
    expect(await preview, '!room_old');
  });

  test('gated reads each get their own room back', () async {
    final core = _OneSlotCore();
    final gate = SingleSlotGate();
    final chat = gate.run(() => _read(core, '!room_open'));
    final p1 = gate.run(() => _read(core, '!room_old1'));
    final p2 = gate.run(() => _read(core, '!room_old2'));
    expect(await chat, '!room_open');
    expect(await p1, '!room_old1');
    expect(await p2, '!room_old2');
  });

  test('a failing read does not block the ones queued behind it', () async {
    final gate = SingleSlotGate();
    final bad = gate.run<String>(() async => throw StateError('boom'));
    final good = gate.run(() async => 'ok');
    await expectLater(bad, throwsStateError);
    expect(await good, 'ok');
  });

  test('RustSdkBackend.getMessages runs through the gate', () {
    final src = File('lib/barechat/backend/rust_sdk_backend.dart')
        .readAsStringSync();
    final at = src.indexOf('Future<BCMessagesResult> getMessages(');
    expect(at, greaterThan(0));
    final body = src.substring(at, at + 400);
    expect(body, contains('_messagesGate.run('));
  });
}
