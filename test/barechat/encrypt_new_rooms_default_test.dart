// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// covers: REQ-E2EE-005
// purpose: createRoom's encryption default is the one settings.xml declares
// for encryptNewRoomsByDefault: with nothing stored a new room is encrypted,
// a stored user choice wins over it, and an explicit per-room choice wins
// over both.
import 'dart:ffi';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal core: records the `enc` argument createRoom passes and answers the
/// job poll with a room id.
class _FakeCore {
  final encs = <int>[];
  final _slots = <String, int>{};
  var _starts = 0;

  int start(Pointer<Utf8> op, int enc) {
    _starts++;
    encs.add(enc);
    _slots[op.toDartString()] = _starts;
    return 0;
  }

  String poll(String name) {
    final id = _slots.remove(name);
    if (id == null) return '{}';
    return '{"room_id":"!r$id:s"}';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeCore core;
  late RustSdkBackend backend;

  setUp(() {
    core = _FakeCore();
    final fns = <String, Function>{
      'barechat_free_string': (Pointer<Utf8> p) => malloc.free(p),
      'barechat_job_poll': (Pointer<Void> h, Pointer<Utf8> name) =>
          core.poll(name.toDartString()).toNativeUtf8(),
      'barechat_create_room':
          (
            Pointer<Void> h,
            Pointer<Utf8> n,
            Pointer<Utf8> t,
            int dm,
            Pointer<Utf8> inv,
            int enc,
            Pointer<Utf8> op,
          ) => core.start(op, enc),
    };
    backend = RustSdkBackend.withLookup((s) => fns[s]);
  });

  Future<int> createdEnc({bool? encrypt}) async {
    expect(await backend.createRoom(name: 'r', encrypt: encrypt), isNotNull);
    return core.encs.single;
  }

  test(
    'nothing stored: a new room is encrypted (settings.xml default)',
    () async {
      SharedPreferences.setMockInitialValues({});
      expect(await createdEnc(), 1);
    },
  );

  test(
    'the user turned the setting off: a new room is not encrypted',
    () async {
      SharedPreferences.setMockInitialValues({
        'encryptNewRoomsByDefault': false,
      });
      expect(await createdEnc(), 0);
    },
  );

  test('explicit off wins over a stored on', () async {
    SharedPreferences.setMockInitialValues({'encryptNewRoomsByDefault': true});
    expect(await createdEnc(encrypt: false), 0);
  });

  test('explicit on wins over a stored off', () async {
    SharedPreferences.setMockInitialValues({'encryptNewRoomsByDefault': false});
    expect(await createdEnc(encrypt: true), 1);
  });
}
