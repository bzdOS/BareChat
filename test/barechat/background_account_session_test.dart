// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/app/background_account_session.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeBackend extends RustSdkBackend {
  final calls = <String>[];
  Object? initError;
  bool disposed = false;

  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async =>
      calls.add('init');

  @override
  Future<void> initOffUi({String? dbPath, required StoreKey storeKey}) async {
    calls.add('initOffUi');
    if (initError != null) throw initError!;
  }

  @override
  bool get isLoggedIn => false;

  @override
  void dispose() => disposed = true;
}

void main() {
  test(
    'start initialises the core off the UI isolate, not via init()',
    () async {
      final fake = _FakeBackend();
      final s = await BackgroundAccountSession.start(
        userId: '@a:x',
        homeserver: 'https://x',
        dbPath: '/nonexistent',
        backendFactory: () => fake,
      );
      expect(fake.calls, ['initOffUi']);
      // Not logged in: no session, handle disposed.
      expect(s, isNull);
      expect(fake.disposed, isTrue);
    },
  );

  test('failing init propagates and yields no session', () async {
    final fake = _FakeBackend()..initError = StateError('boom');
    BackgroundAccountSession? s;
    await expectLater(
      () async => s = await BackgroundAccountSession.start(
        userId: '@a:x',
        homeserver: 'https://x',
        dbPath: '/nonexistent',
        backendFactory: () => fake,
      ),
      throwsA(isA<StateError>()),
    );
    expect(s, isNull);
    expect(fake.calls, ['initOffUi']);
  });
}
