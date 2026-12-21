// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: a store-key timeout is reported as its own exception and shown as
// a localized start-up error with a retry button, not as a network error.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/startup_error_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

// START_STARTUP_STORE_KEY_ERROR_FIXTURE
// purpose: a key lookup that never answers.
// intent: drive the timeout path of key resolution without a device.
// input: none.
// output: a future that never completes.
// sideEffects: none.
class _HangingStoreKeys extends StoreKeyService {
  _HangingStoreKeys() : super(storage: const FlutterSecureStorage());
  @override
  Future<String> keyFor(String dbPath, {String Function(int n)? randomB64}) =>
      Completer<String>().future;
}
// END_STARTUP_STORE_KEY_ERROR_FIXTURE

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('key timeout throws StoreKeyUnavailableException with timedOut', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final tempDir = Directory.systemTemp.createTempSync('barechat_keyerr_');
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(MockMatrixBackend());
    BareChatBackend().storeKeys = _HangingStoreKeys();
    BareChatBackend().storeKeyTimeout = const Duration(milliseconds: 50);
    try {
      await expectLater(
        BareChatBackend().init(dbPath: '${tempDir.path}/barechat.db'),
        throwsA(isA<StoreKeyUnavailableException>().having((e) => e.timedOut, 'timedOut', true)),
      );
    } finally {
      BareChatBackend.resetBackend();
      BareChatBackend.disableTestMode();
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('store-key error screen is localized (ru, en) with a retry button', (tester) async {
    var retried = 0;
    for (final c in <(String, String)>[
      ('ru', 'не смог получить ключ шифрования'),
      ('en', 'could not get its encryption key'),
    ]) {
      await tester.pumpWidget(
        StartupErrorApp(onRetry: () => retried++, storeKeyUnavailable: true, locale: Locale(c.$1)),
      );
      // L10n loads per-locale deferred libraries on first use, which needs
      // real async time: give it that, then assert on the mounted widget.
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(find.textContaining(c.$2), findsOneWidget, reason: c.$1);
      expect(find.textContaining('Server unavailable'), findsNothing);
    }
    await tester.tap(find.byType(ElevatedButton));
    expect(retried, 1);
  });
}
