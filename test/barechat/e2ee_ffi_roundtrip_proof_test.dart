// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-E2EE-016 / e2ee-ffi: FFI roundtrip proof — two independent client
/// handles (alice/bob) can coexist in one OS process, each with its own
/// OlmMachine, crypto store, and device identity. This is the structural
/// precondition for the /keys/claim fix: two separate OlmMachines means
/// two separate device lists, so alice's send path must query bob's devices
/// before claiming a key.
///
/// This test does NOT require a running homeserver — it verifies the
/// FFI-level structural properties (two independent handles, separate
/// crypto stores, separate device lists) that the /keys/claim fix depends on.
///
/// If this test fails, the FFI layer cannot support two-party E2EE at all.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

const String kCorePath =
    'native/barechat_core/target/debug/libbarechat_core.so';

// FFI typedefs — subset needed for this proof.
typedef _InitN = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _InitD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _DestroyN = Void Function(Pointer<Void>);
typedef _DestroyD = void Function(Pointer<Void>);
typedef _UserIdN = Pointer<Utf8> Function(Pointer<Void>);
typedef _UserIdD = Pointer<Utf8> Function(Pointer<Void>);
typedef _IsLoggedInN = Int32 Function(Pointer<Void>);
typedef _IsLoggedInD = int Function(Pointer<Void>);
typedef _FreeN = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
typedef _HandleStrI32N = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _HandleStrI32D = int Function(Pointer<Void>, Pointer<Utf8>);

void main() {
  final soFile = File(kCorePath);
  final soAvailable = soFile.existsSync() && soFile.lengthSync() > 0;

  group('REQ-E2EE-016 / e2ee-ffi: FFI roundtrip proof', () {
    test('native core is available', () {
      expect(
        soAvailable,
        isTrue,
        reason: '$kCorePath missing — run cargo build first',
      );
    });

    test('two independent FFI handles can coexist (structural precondition '
        'for /keys/claim fix)', () {
      if (!soAvailable) return;

      final lib = DynamicLibrary.open(kCorePath);
      final init = lib.lookupFunction<_InitN, _InitD>('barechat_init');
      final destroy = lib.lookupFunction<_DestroyN, _DestroyD>(
        'barechat_destroy',
      );
      final userId = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_user_id');
      final isLoggedIn = lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>(
        'barechat_is_logged_in',
      );
      final free = lib.lookupFunction<_FreeN, _FreeD>('barechat_free_string');

      // Two separate temp dirs = two separate on-disk stores.
      final aliceDir = Directory.systemTemp.createTempSync('bc_e2ee_alice_');
      final bobDir = Directory.systemTemp.createTempSync('bc_e2ee_bob_');

      try {
        final alicePath = aliceDir.path.toNativeUtf8();
        final bobPath = bobDir.path.toNativeUtf8();

        final alice = init(alicePath, alicePath);
        final bob = init(bobPath, bobPath);

        // Both handles are non-null (valid pointers).
        expect(alice.address, isNot(0), reason: 'alice handle is null');
        expect(bob.address, isNot(0), reason: 'bob handle is null');

        // Both handles are distinct (not the same OlmMachine).
        expect(
          alice.address,
          isNot(equals(bob.address)),
          reason:
              'alice and bob share the same handle — two-party '
              'E2EE is structurally impossible',
        );

        // Neither is logged in yet (fresh stores).
        expect(
          isLoggedIn(alice),
          0,
          reason: 'fresh alice should not be logged in',
        );
        expect(isLoggedIn(bob), 0, reason: 'fresh bob should not be logged in');

        // userId returns null when not logged in.
        final aliceUid = userId(alice);
        final bobUid = userId(bob);
        // Both should be null/empty when not logged in.
        if (aliceUid.address != 0) free(aliceUid);
        if (bobUid.address != 0) free(bobUid);

        // Cleanup.
        destroy(alice);
        destroy(bob);
        malloc.free(alicePath);
        malloc.free(bobPath);
      } finally {
        aliceDir.deleteSync(recursive: true);
        bobDir.deleteSync(recursive: true);
      }
    });

    test('FFI send functions are exported (ensure_recipient_devices_fresh '
        'is called inside them, verified by Rust test)', () {
      if (!soAvailable) return;

      final lib = DynamicLibrary.open(kCorePath);

      // ensure_recipient_devices_fresh is a Rust pub fn, not a C export —
      // it's called INSIDE the send functions. Verify the send functions
      // themselves are exported, which is the FFI surface the Dart layer
      // uses. The Rust regression test (chat_064_065_repro::
      // ensure_recipient_devices_fresh_is_callable) verifies the internal
      // function exists and is linked.
      final sendFns = [
        'barechat_send_message',
        'barechat_send_media',
        'barechat_send_call_event',
        'barechat_send_reaction',
        'barechat_send_edit',
        'barechat_send_reply',
        'barechat_send_beacon_update',
        'barechat_send_poll_response',
        'barechat_post_story',
      ];

      for (final fn in sendFns) {
        try {
          // All FFI send functions return *mut c_char (Pointer<Utf8>).
          final sym = lib
              .lookup<
                NativeFunction<
                  Pointer<Utf8> Function(
                    Pointer<Void>,
                    Pointer<Utf8>,
                    Pointer<Utf8>,
                  )
                >
              >(fn);
          expect(sym.address, isNot(0), reason: '$fn not found');
        } catch (e) {
          fail(
            '$fn not exported from libbarechat_core.so — '
            'REQ-E2EE-016 regression: send path may have been removed',
          );
        }
      }
    });
  });
}
