// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: a hung store-key lookup must not crash the engine or silently
// open the store unencrypted. A secured store whose key cannot
// be resolved within [storeKeyTimeout] must surface an error, not null.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

/// START_STORE_KEY_TIMEOUT_FIXTURE
/// purpose: hang the key lookup the way a slow first-time keystore init hangs
/// it, so the resolution timeout fires without needing a device.
/// END_STORE_KEY_TIMEOUT_FIXTURE
class _HangingStoreKeys extends StoreKeyService {
  _HangingStoreKeys() : super(storage: const FlutterSecureStorage());

  @override
  Future<String> keyFor(String dbPath, {String Function(int n)? randomB64}) =>
      Completer<String>().future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempDir = Directory.systemTemp.createTempSync('barechat_storekey_');
    BareChatBackend.enableTestMode();
    // MockMatrixBackend.storeState reports a fresh unencrypted store, which
    // is exactly the first-launch shape under test.
    BareChatBackend.injectTestBackend(MockMatrixBackend());
    BareChatBackend().storeKeys = _HangingStoreKeys();
    BareChatBackend().storeKeyTimeout = const Duration(milliseconds: 50);
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('a hung key lookup on a fresh store surfaces an error, not null', () async {
    // A null storeKey means "open UNENCRYPTED" — the silent-unencrypted second
    // defect. Hanging key resolution must fail loudly instead.
    await expectLater(
      BareChatBackend().init(dbPath: '${tempDir.path}/barechat.db'),
      throwsA(isA<TimeoutException>()),
      reason: 'timed-out key resolution must not open the store unencrypted',
    );
  });
}
