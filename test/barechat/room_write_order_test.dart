// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: The server writes of one room reach the core in the order they were
// asked for, although each runs on its own isolate; rooms do not wait for each
// other. The core is a Dart stand-in (RustSdkBackend.withLookup) and the first
// write is held back by the queue's test seam.
import 'dart:async';
import 'dart:ffi';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> seen;

  RustSdkBackend backend() {
    final fns = <String, Function>{
      'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
      'barechat_send_call_event': (
        Pointer<Void> h,
        Pointer<Utf8> room,
        Pointer<Utf8> type,
        Pointer<Utf8> content,
      ) {
        seen.add('${room.toDartString()} ${type.toDartString()}');
        return '{"event_id":"\$e"}'.toNativeUtf8();
      },
    };
    return RustSdkBackend.withLookup((symbol) => fns[symbol]);
  }

  setUp(() => seen = []);

  test('a held first write is not overtaken; another room is not held',
      () async {
    final b = backend();
    final gate = Completer<void>();
    var held = false;
    b.roomWrites.holdForTest = (lane) async {
      if (held) return;
      held = true;
      await gate.future;
    };

    final invite = b.sendCallEvent('!a:s', 'm.call.invite', '{}');
    final hangup = b.sendCallEvent('!a:s', 'm.call.hangup', '{}');
    final other = b.sendCallEvent('!b:s', 'm.call.invite', '{}');
    await other;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(seen, ['!b:s m.call.invite']);

    gate.complete();
    await Future.wait([invite, hangup]);
    expect(seen, [
      '!b:s m.call.invite',
      '!a:s m.call.invite',
      '!a:s m.call.hangup',
    ]);
  });

  test('a slow write of the room does not hold its call', () async {
    final b = backend();
    final gate = Completer<void>();
    final slow = b.roomWrites.run('!a:s', () => gate.future);

    final hangup = b.sendCallEvent('!a:s', 'm.call.hangup', '{}');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(seen, ['!a:s m.call.hangup']);

    gate.complete();
    await Future.wait([slow, hangup]);
  });

  test('a failed write does not stop the next one', () async {
    final b = backend();
    var first = true;
    b.roomWrites.holdForTest = (lane) async {
      if (!first) return;
      first = false;
      throw StateError('no network');
    };

    final invite = b.sendCallEvent('!a:s', 'm.call.invite', '{}');
    final hangup = b.sendCallEvent('!a:s', 'm.call.hangup', '{}');
    await expectLater(invite, throwsStateError);
    await hangup;
    expect(seen, ['!a:s m.call.hangup']);
  });
}
