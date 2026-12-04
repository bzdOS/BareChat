// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: Behaviour of the history reads of RustSdkBackend against a fake core.
// (1) Reads of different rooms run in parallel, each under its own job slot, and
// each caller is handed its own room's page (the old shared `messages` slot made
// a second start replace the first). (2) The cache-only read returns the cached
// page marked fromCache, and null when the core says the cache is empty or has
// no events (null is "nothing cached", never "empty room").
// covers: REQ-CHAT-075, REQ-CHAT-076
import 'dart:ffi';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeCore {
  /// slot name -> room it was started for (a start under a used name replaces).
  final slots = <String, String>{};
  final pendingTicks = <String, int>{};
  final startedOps = <String>[];
  final cachedPages = <String, String>{};
  var maxInFlight = 0;
  final _inFlight = <String>{};

  int _start(String op, String room, {int ticks = 2}) {
    startedOps.add(op);
    slots[op] = room;
    pendingTicks[op] = ticks;
    _inFlight.add(op);
    if (_inFlight.length > maxInFlight) maxInFlight = _inFlight.length;
    return 0;
  }

  String poll(String op) {
    final room = slots[op];
    if (room == null) return '{}';
    final t = pendingTicks[op]!;
    if (t > 0) {
      pendingTicks[op] = t - 1;
      return '{}';
    }
    _inFlight.remove(op);
    if (op.startsWith('cached_messages')) {
      return cachedPages[room] ?? '{"events":[],"cacheEmpty":true,"fromCache":true}';
    }
    return '{"events":[{"id":"\$live-$room","body":"live $room"}],"end":"t-$room","start":"s"}';
  }

  Map<String, Function> symbols() => {
        'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
        'barechat_job_poll': (Pointer<Void> h, Pointer<Utf8> op) =>
            poll(op.toDartString()).toNativeUtf8(),
        ...{
          'barechat_get_messages_start': (Pointer<Void> h, Pointer<Utf8> r,
                  Pointer<Utf8> f, int l, Pointer<Utf8> op) =>
              _start(op.toDartString(), r.toDartString()),
          'barechat_get_cached_messages': (Pointer<Void> h, Pointer<Utf8> r,
                  int l, Pointer<Utf8> op) =>
              _start(op.toDartString(), r.toDartString(), ticks: 0),
        },
      };
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('overlapping reads of two rooms run in parallel and keep their own pages',
      () async {
    final core = _FakeCore();
    final fns = core.symbols();
    final b = RustSdkBackend.withLookup((s) => fns[s]);
    final results = await Future.wait([b.getMessages('!a:s'), b.getMessages('!b:s')]);
    expect(results[0].events.single.id, r'$live-!a:s');
    expect(results[1].events.single.id, r'$live-!b:s');
    expect(core.maxInFlight, 2, reason: 'both reads must be in the core at once');
    expect(core.startedOps.toSet().length, 2, reason: 'each read has its own slot');
  });

  test('cache read returns the cached page marked fromCache', () async {
    final core = _FakeCore();
    core.cachedPages['!a:s'] =
        '{"events":[{"id":"\$2","body":"new"},{"id":"\$1","body":"old"}],'
        '"end":"","start":"","fromCache":true,"cacheEmpty":false}';
    final fns = core.symbols();
    final b = RustSdkBackend.withLookup((s) => fns[s]);
    final r = await b.getCachedMessages('!a:s');
    expect(r, isNotNull);
    expect(r!.fromCache, isTrue);
    expect(r.events.map((e) => e.id), [r'$2', r'$1']);
    expect(r.end, '');
  });

  test('empty cache gives null, not an empty result', () async {
    final core = _FakeCore();
    final fns = core.symbols();
    final b = RustSdkBackend.withLookup((s) => fns[s]);
    expect(await b.getCachedMessages('!none:s'), isNull);
  });

  test('parseCachedMessages: cacheEmpty and event-less payloads are null', () {
    expect(RustSdkBackend.parseCachedMessages({'cacheEmpty': true, 'events': []}), isNull);
    expect(RustSdkBackend.parseCachedMessages({'events': []}), isNull);
    final r = RustSdkBackend.parseCachedMessages({
      'events': [{'id': r'$1'}],
      'cacheEmpty': false,
    });
    expect(r!.fromCache, isTrue);
    expect(r.events.single.id, r'$1');
  });
}
