// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: a retry after a store-key timeout must not let the first, still
// pending attempt overwrite the key the retry already created the store with.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

// START_STORE_KEY_RACE_FIXTURE
// purpose: in-memory secure storage whose FIRST read hangs until released, like a slow first keystore init.
// intent: reproduce the interleaving of a timed-out first attempt and a retry deterministically.
// input: release() frees the hung read, which then reports "no key".
// output: counts writes and exposes the final stored value.
// sideEffects: none.
class _SlowFirstReadStorage extends FlutterSecureStorage {
  _SlowFirstReadStorage();
  final Map<String, String> data = <String, String>{};
  final Completer<void> _gate = Completer<void>();
  int reads = 0;
  int writes = 0;

  void release() => _gate.complete();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    reads++;
    if (reads == 1) {
      await _gate.future;
      return null;
    }
    return data[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    writes++;
    data[key] = value!;
  }
}

class _KeyRecordingBackend extends MockMatrixBackend {
  String? lastStoreKey;
  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {
    lastStoreKey = storeKey.value;
    await super.init(dbPath: dbPath, storeKey: storeKey);
  }
}
// END_STORE_KEY_RACE_FIXTURE

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempDir = Directory.systemTemp.createTempSync('barechat_keyrace_');
    BareChatBackend.enableTestMode();
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  // START_STORE_KEY_RACE_TEST
  // purpose: first attempt times out, retry starts while it is pending, then it completes.
  // intent: the key handed to the store must be the single key left in secure storage.
  // input: none.
  // output: test results.
  // sideEffects: temp directory only.
  testWidgets('a late first attempt does not overwrite the key the retry used', (tester) async {
    final storage = _SlowFirstReadStorage();
    final backend = _KeyRecordingBackend();
    BareChatBackend.injectTestBackend(backend);
    BareChatBackend().storeKeys = StoreKeyService(storage: storage);
    final path = '${tempDir.path}/barechat.db';

    BareChatBackend().storeKeyTimeout = const Duration(milliseconds: 100);
    final firstAttempt = expectLater(BareChatBackend().init(dbPath: path), throwsA(isA<TimeoutException>()));
    await tester.pump(const Duration(milliseconds: 150));
    await firstAttempt;

    BareChatBackend().storeKeyTimeout = const Duration(seconds: 5);
    final retry = BareChatBackend().init(dbPath: path);
    await tester.pump(const Duration(milliseconds: 100));
    storage.release();
    await retry;
    await tester.pump(const Duration(milliseconds: 100));

    final stored = storage.data[StoreKeyService.secureStorageKeyFor(path)];
    expect(backend.lastStoreKey, isNotNull);
    expect(stored, backend.lastStoreKey, reason: 'the stored key must be the one the store was created with');
    expect(storage.writes, 1, reason: 'exactly one key may ever be minted');
  });
  // END_STORE_KEY_RACE_TEST
}
