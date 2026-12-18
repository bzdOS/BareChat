// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The at-rest store key: how it is generated, where it is kept, and the
// properties that matter if it is ever to be worth having. A key that is
// predictable, shared between accounts, or silently regenerated would leave
// the encryption looking present while buying nothing.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

String _testRandomB64(int n) {
  final rng = Random.secure();
  final bytes = Uint8List(n);
  for (var i = 0; i < n; i++) {
    bytes[i] = rng.nextInt(256);
  }
  return base64.encode(bytes);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, String> store;
  late StoreKeyService keys;

  setUp(() {
    store = <String, String>{};
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      store,
    );
    keys = StoreKeyService(storage: const FlutterSecureStorage(), randomB64: _testRandomB64);
  });

  // covers: REQ-E2EE-014
  group('StoreKeyService', () {
    test('a generated key is exactly 32 bytes of base64', () async {
      final key = await keys.keyFor('/data/app/store');
      // The Rust side (decode_store_key) requires exactly 32 bytes and
      // refuses anything else rather than padding or truncating, so a
      // mismatch here would mean the store never opens at all.
      expect(base64.decode(key), hasLength(kStoreKeyBytes));
    });

    test('the same store path keeps the same key across calls', () async {
      final first = await keys.keyFor('/data/app/store');
      final second = await keys.keyFor('/data/app/store');
      // Regenerating per call would make every launch produce a store it
      // could not reopen.
      expect(second, first);
    });

    test('different accounts get different keys', () async {
      final a = await keys.keyFor('/data/app/account_a');
      final b = await keys.keyFor('/data/app/account_b');
      // AccountManager gives every account its own store directory; sharing
      // one key would mean a single compromised key exposes all of them.
      expect(a, isNot(b));
    });

    test(
      'two freshly generated keys differ — the source is not a fixed seed',
      () async {
        final a = await keys.keyFor('/p/1');
        final b = await keys.keyFor('/p/2');
        final c = await keys.keyFor('/p/3');
        expect({a, b, c}, hasLength(3));
      },
    );

    test('existingKeyFor does not create one', () async {
      expect(await keys.existingKeyFor('/data/app/store'), isNull);
      // Nothing was written just by asking.
      expect(store, isEmpty);

      final created = await keys.keyFor('/data/app/store');
      expect(await keys.existingKeyFor('/data/app/store'), created);
    });

    test('forget removes the key so the store becomes unopenable', () async {
      await keys.keyFor('/data/app/store');
      await keys.forget('/data/app/store');

      expect(await keys.existingKeyFor('/data/app/store'), isNull);
      // This is the point of forget(): it is called when the store directory
      // itself is discarded (logout, account removal), so leaving the secret
      // behind would keep an unusable key forever.
      expect(store, isEmpty);
    });

    test('forget only affects the account it names', () async {
      final a = await keys.keyFor('/data/app/account_a');
      await keys.keyFor('/data/app/account_b');

      await keys.forget('/data/app/account_b');

      expect(await keys.existingKeyFor('/data/app/account_a'), a);
      expect(await keys.existingKeyFor('/data/app/account_b'), isNull);
    });

    test(
      'the secure-storage key name is derived from the path, not the path itself',
      () {
        // An absolute filesystem path carries separators, and on Windows a
        // drive letter and colon, which are not safe to assume every backend
        // accepts verbatim in a key name.
        final name = StoreKeyService.secureStorageKeyFor(r'C:\Users\a\store');
        expect(name, startsWith('store_key_'));
        expect(name, isNot(contains(r'\')));
        expect(name, isNot(contains(':')));
      },
    );

    test('distinct paths never collide in the secure-storage namespace', () {
      final a = StoreKeyService.secureStorageKeyFor('/data/a');
      final b = StoreKeyService.secureStorageKeyFor('/data/b');
      final c = StoreKeyService.secureStorageKeyFor('/data/a/b');
      expect({a, b, c}, hasLength(3));
    });
  });

  group('BCStoreState', () {
    test('reads what barechat_store_state actually returns', () {
      final fresh = BCStoreState.fromJson({
        'exists': false,
        'encrypted': false,
        'needs_migration': false,
      });
      expect(fresh.isFresh, isTrue);
      expect(fresh.needsMigration, isFalse);

      final encrypted = BCStoreState.fromJson({
        'exists': true,
        'encrypted': true,
        'needs_migration': false,
      });
      expect(encrypted.isFresh, isFalse);
      expect(encrypted.encrypted, isTrue);

      final legacy = BCStoreState.fromJson({
        'exists': true,
        'encrypted': false,
        'needs_migration': true,
      });
      expect(legacy.needsMigration, isTrue);
      expect(legacy.encrypted, isFalse);
    });

    test('a missing field reads as false rather than throwing', () {
      // Fails safe in the direction that matters: an unparseable response
      // must not be read as "already encrypted", which would make the caller
      // pass a key to a store that has none.
      final state = BCStoreState.fromJson(<String, dynamic>{});
      expect(state.exists, isFalse);
      expect(state.encrypted, isFalse);
      expect(state.needsMigration, isFalse);
    });
  });
}
