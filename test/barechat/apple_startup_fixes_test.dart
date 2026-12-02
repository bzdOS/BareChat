// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: the Apple start-up hangs stay fixed: an iOS container UUID change
// keeps the same keychain key name (with migration of the old name), the
// macOS reply action carries a placeholder, and any start-up exception shows
// the error screen.
import 'package:barechat/barechat/app/push_usecase.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/startup.dart';
import 'package:barechat/barechat/startup_error_app.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

const _u1 = '11111111-2222-3333-4444-555555555555';
const _u2 = 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE';
String _p(String uuid, {String pre = ''}) =>
    '$pre/var/mobile/Containers/Data/Application/$uuid/Documents/barechat.db';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('store key name', () {
    test('two container UUIDs give the same name, also under /private', () {
      expect(StoreKeyService.secureStorageKeyFor(_p(_u1)),
          StoreKeyService.secureStorageKeyFor(_p(_u2)));
      expect(StoreKeyService.secureStorageKeyFor(_p(_u1, pre: '/private')),
          StoreKeyService.secureStorageKeyFor(_p(_u2)));
    });
    test('non-iOS paths are unchanged', () {
      for (final p in ['/home/u/.local/barechat.db', r'C:\Users\u\barechat.db', '/data/user/0/app/barechat.db']) {
        expect(StoreKeyService.secureStorageKeyFor(p),
            StoreKeyService.legacySecureStorageKeyFor(p));
      }
    });
  });

  group('store key migration', () {
    late Map<String, String> store;
    late StoreKeyService keys;
    setUp(() {
      store = {};
      FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(store);
      keys = StoreKeyService(storage: const FlutterSecureStorage());
    });
    test('old-name key is found, copied to the new name, old kept', () async {
      final path = _p(_u1);
      final oldName = StoreKeyService.legacySecureStorageKeyFor(path);
      store[oldName] = 'OLDKEY';
      expect(await keys.keyFor(path), 'OLDKEY');
      expect(store[StoreKeyService.secureStorageKeyFor(path)], 'OLDKEY');
      expect(store[oldName], 'OLDKEY');
      // After a UUID change the new name still resolves.
      expect(await keys.existingKeyFor(_p(_u2)), 'OLDKEY');
    });
    test('new name wins over old; nothing stored gives null', () async {
      final path = _p(_u1);
      store[StoreKeyService.legacySecureStorageKeyFor(path)] = 'OLD';
      store[StoreKeyService.secureStorageKeyFor(path)] = 'NEW';
      expect(await keys.existingKeyFor(path), 'NEW');
      store.clear();
      expect(await keys.existingKeyFor(path), isNull);
    });
  });

  group('reply action placeholder', () {
    for (final (name, cats) in [
      ('push', PushUseCase.notificationCategoriesForTest),
      ('sync', SyncUseCase.darwinCategoriesForTest),
    ]) {
      test('$name', () {
        final reply = cats.single.actions.firstWhere((a) => a.identifier == 'reply');
        expect(reply.placeholder, isNotNull);
        expect(reply.placeholder, isNotEmpty);
      });
    }
  });

  group('startup errors', () {
    testWidgets('a plain StateError shows StartupErrorApp', (tester) async {
      final w = await runStartupSteps([() async => throw StateError('boom')], () {});
      expect(w, isA<StartupErrorApp>());
      expect((w! as StartupErrorApp).storeKeyUnavailable, isFalse);
      await tester.pumpWidget(w);
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(find.textContaining('Server unavailable'), findsOneWidget);
    });
    test('store-key failure keeps its specific screen; success gives null', () async {
      final w = await runStartupSteps(
          [() async => throw StoreKeyUnavailableException(null, timedOut: true)], () {});
      expect((w! as StartupErrorApp).storeKeyUnavailable, isTrue);
      expect(await runStartupSteps([() async {}], () {}), isNull);
    });
  });
}
