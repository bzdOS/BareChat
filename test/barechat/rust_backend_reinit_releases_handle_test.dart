// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: A second init/initOffUi on a RustSdkBackend that already holds a
// live native handle releases the old handle (native destroy) exactly once,
// after the background reads still inside the core on it have ended, and the
// new handle is the live one. Without the release every re-init leaked a whole
// native client (Client, crypto flusher, tasks, open store).
import 'dart:async';
import 'dart:ffi';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Core {
  var nextHandle = 100;
  final destroyed = <int>[];
  final inited = <int>[];

  Function? lookup(String symbol) {
    switch (symbol) {
      case 'barechat_init':
        return (Pointer<Utf8> p, Pointer<Utf8> k) {
          final a = nextHandle++;
          inited.add(a);
          return Pointer<Void>.fromAddress(a);
        };
      case 'barechat_destroy':
        return (Pointer<Void> h) => destroyed.add(h.address);
      case 'barechat_user_id':
        return (Pointer<Void> h) => nullptr.cast<Utf8>();
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('init twice: first handle destroyed once, second is live', () async {
    final core = _Core();
    final b = RustSdkBackend.withLookup(core.lookup, handleAddress: 7);
    await b.init(storeKey: const StoreKey.unencrypted());
    expect(core.inited, [100]);
    expect(core.destroyed, [
      7,
    ], reason: 'the construction-time handle is replaced');
    await b.init(storeKey: const StoreKey.unencrypted());
    expect(core.inited, [100, 101]);
    expect(core.destroyed, [7, 100]);
    b.dispose();
    expect(core.destroyed, [
      7,
      100,
      101,
    ], reason: 'the live one goes on dispose');
    b.dispose();
    expect(core.destroyed.length, 3, reason: 'never destroyed twice');
  });

  test(
    'init while a background read is in flight waits for the read',
    () async {
      final core = _Core();
      final b = RustSdkBackend.withLookup(core.lookup, handleAddress: 7);
      final gate = Completer<void>();
      final read = b.guardedReadForTest(() => gate.future);
      await b.init(storeKey: const StoreKey.unencrypted());
      expect(core.inited, [100]);
      expect(
        core.destroyed,
        isEmpty,
        reason: 'the old handle is still in use by the read',
      );
      expect(b.retiredHandleCountForTest, 1);
      gate.complete();
      await read;
      expect(core.destroyed, [7]);
      expect(b.retiredHandleCountForTest, 0);
      b.dispose();
      expect(core.destroyed, [7, 100]);
    },
  );

  test(
    'dispose deferred by a read, then init: old destroyed once, new live',
    () async {
      final core = _Core();
      final b = RustSdkBackend.withLookup(core.lookup, handleAddress: 7);
      final gate = Completer<void>();
      final read = b.guardedReadForTest(() => gate.future);
      b.dispose();
      await b.init(storeKey: const StoreKey.unencrypted());
      gate.complete();
      await read;
      expect(core.destroyed, [7]);
      b.dispose();
      expect(core.destroyed, [7, 100]);
    },
  );

  test('withLookup omitting wake symbols binds no real wake function', () {
    // Class guard for the finalize segfault: wake registration is optional.
    // A fake lookup that provides no wake symbol leaves the binding null
    // instead of resolving the real wake function, which dispose() would
    // call with the fake handle.
    final b = RustSdkBackend.withLookup((_) => null);
    expect(
      b.syncWakeSupported,
      isFalse,
      reason:
          'an un-provided optional wake symbol must not bind the real library',
    );
  });
}
