// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The recovery key the user has not confirmed yet: kept in secure storage
// only, per account, and gone with sign-out, data reset and account removal.

import 'package:barechat/barechat/app/recovery_key_keeper.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../mocks/mock_matrix_backend.dart';

/// A keyring that takes nothing new.
class _Refusing extends TestFlutterSecureStoragePlatform {
  _Refusing(super.data);

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) => throw Exception('no secure storage');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, String> held;

  setUp(() {
    held = {};
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      held,
    );
  });

  test('kept until forgotten, one per account', () async {
    final keeper = RecoveryKeyKeeper();
    expect(await keeper.keep('/a', 'key a'), isTrue);
    expect(await keeper.keep('/b', 'key b'), isTrue);
    expect(await keeper.unsaved('/a'), 'key a');
    expect(await keeper.unsaved('/a'), 'key a');
    expect(await keeper.forget('/a'), isTrue);
    expect(await keeper.unsaved('/a'), isNull);
    expect(await keeper.unsaved('/b'), 'key b');
  });

  test('a storage that refuses keeps nothing, not even the older key', () async {
    final keeper = RecoveryKeyKeeper();
    await keeper.keep('/a', 'old key');
    FlutterSecureStoragePlatform.instance = _Refusing(held);
    expect(await keeper.keep('/a', 'new key'), isFalse);
    expect(held, isEmpty);
  });

  test('sign-out and data reset delete it', () async {
    final backend = MockMatrixBackend();
    when(() => backend.wipeStore(any())).thenAnswer((_) async {});
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(() {
      BareChatBackend.resetBackend();
      BareChatBackend.disableTestMode();
    });
    await BareChatBackend().init(dbPath: ':memory:');
    expect(await BareChatBackend().keepRecoveryKey('key'), isTrue);
    expect(held.keys.where((k) => k.startsWith('recovery_key_')), hasLength(1));
    await BareChatBackend().wipeStore();
    await pumpEventQueue();
    expect(held.keys.where((k) => k.startsWith('recovery_key_')), isEmpty);
  });
}
