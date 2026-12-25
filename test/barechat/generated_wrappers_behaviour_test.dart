// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: Behaviour of the GENERATED backend wrappers, one per result shape of
// ffi_spec.yaml (event_id, status, count, text, raw, list). The backend is built
// with RustSdkBackend.withLookup, so every native symbol named below is a Dart
// closure standing in for the core: the test asserts what the wrapper returns
// for a good answer, what it hands to the core, and that an error answer from
// the core becomes the typed error (CoreError / Exception) with the core's text.
// A symbol this file does not name is bound to the real library and never called.
import 'dart:ffi';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

/// A core answer as the C string the wrapper frees through barechat_free_string.
Pointer<Utf8> _answer(String s) => s.toNativeUtf8();

void main() {
  late List<String> seen;
  late String nextAnswer;
  late int nextStatus;
  late String lastError;

  RustSdkBackend backend() {
    final fns = <String, Function>{
      'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
      'barechat_last_error': (Pointer<Void> h) => _answer(lastError),
      'barechat_send_call_event': (
        Pointer<Void> h,
        Pointer<Utf8> room,
        Pointer<Utf8> type,
        Pointer<Utf8> content,
      ) {
        seen.addAll([
          room.toDartString(),
          type.toDartString(),
          content.toDartString(),
        ]);
        return _answer(nextAnswer);
      },
      'barechat_forget_start': (
        Pointer<Void> h,
        Pointer<Utf8> room,
        Pointer<Utf8> op,
      ) {
        seen.add(room.toDartString());
        return nextStatus;
      },
      'barechat_job_poll': (Pointer<Void> h, Pointer<Utf8> op) =>
          _answer('{"ok":true}'),
      'barechat_media_cache_size': (Pointer<Void> h) => nextStatus,
      'barechat_erase_room_media': (Pointer<Void> h, Pointer<Utf8> room) {
        seen.add(room.toDartString());
        return nextStatus;
      },
      'barechat_get_access_token': (Pointer<Void> h) =>
          nextAnswer.isEmpty ? nullptr.cast<Utf8>() : _answer(nextAnswer),
      'barechat_export_session':
          (Pointer<Void> h, Pointer<Utf8> pass, Pointer<Utf8> path) {
            seen.addAll([pass.toDartString(), path.toDartString()]);
            return _answer(nextAnswer);
          },
      'barechat_verification_incoming': (Pointer<Void> h) =>
          _answer(nextAnswer),
    };
    return RustSdkBackend.withLookup((symbol) => fns[symbol]);
  }

  setUp(() {
    seen = [];
    nextAnswer = '';
    nextStatus = 0;
    lastError = '';
  });

  group('event_id', () {
    test('returns the event id and passes the arguments to the core', () async {
      nextAnswer = '{"event_id":"\$e1"}';
      expect(await backend().sendCallEvent('!r:s', 'm.call', '{"a":1}'), r'$e1');
      expect(seen, ['!r:s', 'm.call', '{"a":1}']);
    });

    test('an answer without an event id is null', () async {
      nextAnswer = '{}';
      expect(await backend().sendCallEvent('!r:s', 'm.call', '{}'), isNull);
    });

    test('an error answer throws CoreError with the core message', () async {
      nextAnswer = '{"error":"no such room"}';
      await expectLater(
        backend().sendCallEvent('!r:s', 'm.call', '{}'),
        throwsA(
          isA<CoreError>().having((e) => e.message, 'message', 'no such room'),
        ),
      );
    });
  });

  group('status', () {
    test('zero completes and passes the argument', () async {
      await backend().forget('!r:s');
      expect(seen, ['!r:s']);
    });

    test('non-zero throws with the core last-error text', () {
      nextStatus = 1;
      lastError = 'room is gone';
      expect(
        () => backend().forget('!r:s'),
        throwsA(
          predicate((e) => e.toString() == 'Exception: Forget failed: room is gone'),
        ),
      );
    });

    test('non-zero without a last-error text throws the plain message', () {
      nextStatus = 1;
      expect(
        () => backend().forget('!r:s'),
        throwsA(predicate((e) => e.toString() == 'Exception: Forget failed')),
      );
    });
  });

  group('count', () {
    test('returns the core value as is', () async {
      nextStatus = 4096;
      expect(await backend().mediaCacheSize(), 4096);
    });

    test('a count with an argument passes it and returns the value', () async {
      nextStatus = 7;
      expect(await backend().eraseRoomMedia('!r:s'), 7);
      expect(seen, ['!r:s']);
    });

    test('a negative count is returned, not thrown', () async {
      nextStatus = -1;
      expect(await backend().mediaCacheSize(), -1);
    });
  });

  group('text', () {
    test('returns the string as is, without JSON decoding', () async {
      nextAnswer = 'syt_token';
      expect(await backend().getAccessToken(), 'syt_token');
    });

    test('a null pointer is null', () async {
      nextAnswer = '';
      expect(await backend().getAccessToken(), isNull);
    });
  });

  group('raw', () {
    test('returns the core JSON text unchanged', () async {
      nextAnswer = '{"user_id":"@a:s","device":"D"}';
      expect(await backend().exportSession('pw', '/f'), nextAnswer);
      expect(seen, ['pw', '/f']);
    });

    test('an error answer throws CoreError with the core message', () async {
      nextAnswer = '{"error":"wrong passphrase"}';
      await expectLater(
        backend().exportSession('pw', '/f'),
        throwsA(
          isA<CoreError>().having((e) => e.message, 'message', 'wrong passphrase'),
        ),
      );
    });
  });

  group('list', () {
    test('returns the decoded list', () async {
      nextAnswer = '[{"flow_id":"f1"},{"flow_id":"f2"}]';
      expect(await backend().verificationIncoming(), [
        {'flow_id': 'f1'},
        {'flow_id': 'f2'},
      ]);
    });

    test('an error answer is the documented empty list, not a throw', () async {
      nextAnswer = '{"error":"no client"}';
      expect(await backend().verificationIncoming(), isEmpty);
    });
  });
}
