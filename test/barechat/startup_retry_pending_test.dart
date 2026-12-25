// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Retry while the first question to the keyring is still unanswered (its
// wallet dialog is on the screen): the retry joins it, one key is written.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/startup_retry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Retry after a timeout joins the pending lookup: one key', () async {
    SharedPreferences.setMockInitialValues({});
    final dialog = Completer<void>();
    var reads = 0;
    final storage = Storage(() {
      reads++;
      return dialog.future;
    });
    final launch = Launch('/nowhere/barechat.db', storage);
    BareChatBackend().storeKeyTimeout = const Duration(milliseconds: 50);

    final screen = await launch.start();
    expect(screen!.storeKeyUnavailable, isTrue);
    expect(reads, 1);

    BareChatBackend().storeKeyTimeout = const Duration(seconds: 20);
    final retried = launch.retry(screen);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(reads, 1, reason: 'the retry waits for the first lookup');
    dialog.complete();
    expect((await retried)?.error, isNull);
    expect(storage.written, hasLength(1));
    expect(launch.clients.last.openedWith, newKey);
  });
}
