// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-MISC-035: RustSdkBackend.agentHttp, the Dart side of the core's agent
// HTTP job: it starts the job with the request JSON, polls the slot until the
// core has an answer, returns it, and calls the core's cancel when the abort
// future completes. The core is a Dart closure here (RustSdkBackend.withLookup);
// the core's own behaviour is tested in native/barechat_core/src/tests_agent_http.rs.
import 'dart:convert';
import 'dart:ffi';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('starts the job with the request, polls until the answer, returns it', () async {
    final started = <String>[];
    var polls = 0;
    final b = RustSdkBackend.withLookup((symbol) => <String, Function>{
          'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
          'barechat_agent_http_start':
              (Pointer<Void> h, Pointer<Utf8> req, Pointer<Utf8> op) {
            started.add(req.toDartString());
            started.add(op.toDartString());
            return 0;
          },
          'barechat_job_poll': (Pointer<Void> h, Pointer<Utf8> op) {
            expect(op.toDartString(), started[1], reason: 'polls its own slot');
            polls++;
            return (polls < 3 ? '{}' : '{"ok":true,"status":200,"body":{"a":1}}')
                .toNativeUtf8();
          },
        }[symbol]);
    final res = await b.agentHttp({'method': 'GET', 'url': 'http://x/', 'headers': {'x-api-key': 'k'}});
    expect(res['ok'], true);
    expect(res['body'], {'a': 1});
    expect(polls, 3, reason: 'two pending polls, then the answer');
    expect(jsonDecode(started[0])['url'], 'http://x/');
    expect(jsonDecode(started[0])['headers'], {'x-api-key': 'k'});
    expect(started[1], contains(':'), reason: 'a per-call slot, dropped by the core after the read');
  });

  test('a refused start throws; an abort calls the core cancel with the same slot', () async {
    final b0 = RustSdkBackend.withLookup((symbol) => <String, Function>{
          'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
          'barechat_last_error': (Pointer<Void> h) => 'refused'.toNativeUtf8(),
          'barechat_agent_http_start': (Pointer<Void> h, Pointer<Utf8> r, Pointer<Utf8> o) => -1,
        }[symbol]);
    await expectLater(b0.agentHttp({'method': 'GET'}), throwsException);

    String? slot;
    String? cancelled;
    var aborted = false;
    final b = RustSdkBackend.withLookup((symbol) => <String, Function>{
          'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
          'barechat_agent_http_start': (Pointer<Void> h, Pointer<Utf8> r, Pointer<Utf8> o) {
            slot = o.toDartString();
            return 0;
          },
          'barechat_agent_http_cancel': (Pointer<Void> h, Pointer<Utf8> o) {
            cancelled = o.toDartString();
            aborted = true;
            return 1;
          },
          'barechat_job_poll': (Pointer<Void> h, Pointer<Utf8> o) => (aborted
                  ? '{"ok":false,"error_kind":"aborted"}'
                  : '{}')
              .toNativeUtf8(),
        }[symbol]);
    final abort = Future<void>.delayed(const Duration(milliseconds: 120));
    final res = await b.agentHttp({'method': 'GET'}, abort: abort);
    expect(res['error_kind'], 'aborted');
    expect(cancelled, slot);
  });
}
