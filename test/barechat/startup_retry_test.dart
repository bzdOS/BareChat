// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Retry on the start-up error screen after the keyring refused to answer. It
// ended in `LateInitializationError: Field '_sync'`: the first init() left a
// client behind and no sync.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/startup_retry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Retry after the keyring failed opens the store and the session',
    () async {
      SharedPreferences.setMockInitialValues({});
      var answers = false;
      final storage = Storage(() async {
        if (!answers) throw PlatformException(code: 'KeyringLocked');
      });
      const db = '/nowhere/barechat.db';
      final launch = Launch(db, storage, existing: true);
      storage.values = {
        'store_key_L25vd2hlcmUvYmFyZWNoYXQuZGI=': 'b2xkLWtleQ==',
      };

      final screen = await launch.start();
      expect(screen!.storeKeyUnavailable, isTrue);

      answers = true;
      expect((await launch.retry(screen))?.error, isNull);
      expect(launch.clients.last.openedWith, 'b2xkLWtleQ==');
      expect(launch.clients.last.isLoggedIn, isTrue);
      expect(storage.written, isEmpty, reason: 'the old key, no new one');
    },
  );
}
