// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_lock_usecase.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, String> store;

  setUp(() {
    store = <String, String>{};
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      store,
    );
  });

  group('AppLockUseCase', () {
    test('hasPin is false until a PIN is set', () async {
      final lock = AppLockUseCase(storage: const FlutterSecureStorage());
      expect(await lock.hasPin(), isFalse);
      await lock.setPin('1234');
      expect(await lock.hasPin(), isTrue);
    });

    test(
      'verifyPin accepts leading/trailing zeros exactly (FC #2388)',
      () async {
        final lock = AppLockUseCase(storage: const FlutterSecureStorage());
        await lock.setPin('00123');
        expect(await lock.verifyPin('00123'), isTrue);
        // No numeric coercion anywhere in the PIN path — "123" must not match
        // a PIN stored as "00123".
        expect(await lock.verifyPin('123'), isFalse);
        expect(await lock.verifyPin('00124'), isFalse);
      },
    );

    test(
      'clearPin removes the stored PIN so hasPin/verifyPin fail closed',
      () async {
        final lock = AppLockUseCase(storage: const FlutterSecureStorage());
        await lock.setPin('4242');
        expect(await lock.hasPin(), isTrue);

        await lock.clearPin();
        expect(await lock.hasPin(), isFalse);
        expect(await lock.verifyPin('4242'), isFalse);
      },
    );

    test(
      'the PIN only ever lives in secure storage, never a plain map key like SharedPreferences',
      () async {
        final lock = AppLockUseCase(storage: const FlutterSecureStorage());
        await lock.setPin('9999');
        expect(store.containsKey('barechat_app_lock_pin'), isTrue);
        expect(store['barechat_app_lock_pin'], '9999');
      },
    );
  });

  group('BiometricUseCase', () {
    test(
      'isAvailable never throws when no biometric platform channel exists',
      () async {
        final biometric = BiometricUseCase();
        expect(await biometric.isAvailable(), isFalse);
      },
    );

    test(
      'authenticate never throws and fails closed when unavailable',
      () async {
        final biometric = BiometricUseCase();
        expect(await biometric.authenticate(), isFalse);
      },
    );
  });
}
