// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: leave, kick, ban, forget and set-unread-flag of RustSdkBackend run as
// core background jobs: the start call returns at once, the Future stays pending
// while the core job is open (and the event loop keeps running), completes when
// the job result arrives, and throws with the core's own text when the job fails.
// The blocking FFI symbols are not even provided to the fake, so a call that
// still used them could not work.
// covers: REQ-ROOM-045
import 'dart:ffi';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeCore {
  /// What each start saw: symbol, then its string args (null for a null pointer).
  final starts = <List<Object?>>[];
  final ops = <String>[];
  var startCode = 0;

  /// While false every poll answers "{}" (job still open).
  var releaseAll = false;
  String outcome = '{"ok":true}';

  String? _s(Pointer<Utf8> p) => p == nullptr ? null : p.toDartString();

  int _start(String name, List<Object?> args, Pointer<Utf8> op) {
    final o = op.toDartString();
    ops.add(o);
    starts.add([name, ...args]);
    return startCode;
  }

  String poll(String op) => releaseAll ? outcome : '{}';

  Map<String, Function> symbols() => {
        'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
        // no last-error text: the refused-start path asks for it
        'barechat_last_error': (Pointer<Void> h) => nullptr,
        'barechat_job_poll': (Pointer<Void> h, Pointer<Utf8> op) =>
            poll(op.toDartString()).toNativeUtf8(),
        'barechat_leave_room_start': (Pointer<Void> h, Pointer<Utf8> r, Pointer<Utf8> op) =>
            _start('leave', [_s(r)], op),
        'barechat_forget_start': (Pointer<Void> h, Pointer<Utf8> r, Pointer<Utf8> op) =>
            _start('forget', [_s(r)], op),
        'barechat_set_unread_flag_start':
            (Pointer<Void> h, Pointer<Utf8> r, int u, Pointer<Utf8> op) =>
                _start('unread', [_s(r), u], op),
        'barechat_kick_user_start': (Pointer<Void> h, Pointer<Utf8> r, Pointer<Utf8> u,
                Pointer<Utf8> reason, Pointer<Utf8> op) =>
            _start('kick', [_s(r), _s(u), _s(reason)], op),
        'barechat_ban_user_start': (Pointer<Void> h, Pointer<Utf8> r, Pointer<Utf8> u,
                Pointer<Utf8> reason, Pointer<Utf8> op) =>
            _start('ban', [_s(r), _s(u), _s(reason)], op),
      };
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late _FakeCore core;
  late RustSdkBackend b;
  setUp(() {
    core = _FakeCore();
    final fns = core.symbols();
    b = RustSdkBackend.withLookup((s) => fns[s]);
  });

  /// Starts [call], lets the event loop run for 300 ms (a blocked isolate could
  /// not run this timer in time), and returns whether the Future finished.
  Future<bool> pendingAfterDelay(Future<void> f) async {
    var done = false;
    f.then((_) => done = true, onError: (_) => done = true);
    final sw = Stopwatch()..start();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(sw.elapsedMilliseconds, lessThan(1500), reason: 'event loop must keep running');
    return !done;
  }

  final calls = <String, Future<void> Function(RustSdkBackend)>{
    'leave': (b) => b.leaveRoom('!r:s'),
    'forget': (b) => b.forget('!r:s'),
    'unread': (b) => b.setUnreadFlag('!r:s', 1),
    'kick': (b) => b.kickUser('!r:s', '@u:s', reason: 'spam'),
    'ban': (b) => b.banUser('!r:s', '@u:s'),
  };

  for (final e in calls.entries) {
    test('${e.key}: pending while the core job is open, completes with its result', () async {
      final f = e.value(b);
      expect(await pendingAfterDelay(f), isTrue, reason: 'job still open');
      expect(core.starts.single.first, e.key);
      core.releaseAll = true;
      await f.timeout(const Duration(seconds: 5));
    });

    test('${e.key}: a failed job throws with the core\'s failure text', () async {
      core.releaseAll = true;
      core.outcome = '{"error":"homeserver said no"}';
      await expectLater(
        e.value(b),
        throwsA(predicate((x) => x.toString().contains('homeserver said no'))),
      );
    });

    test('${e.key}: a refused start throws and never waits', () async {
      core.startCode = -1;
      await expectLater(e.value(b), throwsA(isA<Exception>()));
    });
  }

  test('start receives the strings, a null reason as a null pointer, and a per-call slot', () async {
    core.releaseAll = true;
    await b.kickUser('!r:s', '@u:s', reason: 'spam');
    await b.banUser('!r:s', '@u:s');
    await b.setUnreadFlag('!r:s', 1);
    expect(core.starts[0], ['kick', '!r:s', '@u:s', 'spam']);
    expect(core.starts[1], ['ban', '!r:s', '@u:s', null]);
    expect(core.starts[2], ['unread', '!r:s', 1]);
    expect(core.ops.toSet().length, 3, reason: 'each call has its own slot');
    expect(core.ops.every((o) => o.contains(':')), isTrue,
        reason: 'a name with ":" is a per-call slot the core drops once read');
  });
}
