// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Without an unlocked Secret Service every secure-storage call throws a
// PlatformException. Unsent message text must still survive an app restart
// (a new load) and must still be removed with the account.
import 'dart:io';

import 'package:barechat/barechat/app/failed_send_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
const _f = FailedSend(
  id: 't1',
  body: 'unsent text',
  messageType: 'm.text',
  createdAtMs: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('failed_send_fb');
    FailedSendStore.fallbackDirOverride = tmp;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          throw PlatformException(
            code: 'Libsecret error',
            message:
                'Object does not exist at path /org/freedesktop/secrets/collection/login',
          );
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
    FailedSendStore.fallbackDirOverride = null;
    tmp.deleteSync(recursive: true);
  });

  test('text survives a restart when secure storage throws', () async {
    await FailedSendStore.add('@me:s', '!r:s', _f);
    // a "restart": nothing is cached in memory, load reads storage afresh
    final back = await FailedSendStore.load('@me:s', '!r:s');
    expect(back.map((e) => e.body), ['unsent text']);
    expect(await FailedSendStore.load('@other:s', '!r:s'), isEmpty);
  });

  test('remove drops the fallback copy', () async {
    await FailedSendStore.add('@me:s', '!r:s', _f);
    await FailedSendStore.remove('@me:s', '!r:s', 't1');
    expect(await FailedSendStore.load('@me:s', '!r:s'), isEmpty);
  });

  test('account removal deletes the fallback copy', () async {
    await FailedSendStore.add('@me:s', '!a:s', _f);
    await FailedSendStore.add('@me:s', '!b:s', _f);
    await FailedSendStore.add('@other:s', '!a:s', _f);
    await FailedSendStore.clearForUser('@me:s');
    expect(await FailedSendStore.load('@me:s', '!a:s'), isEmpty);
    expect(await FailedSendStore.load('@me:s', '!b:s'), isEmpty);
    expect(await FailedSendStore.load('@other:s', '!a:s'), hasLength(1));
    await FailedSendStore.clearForUser('@other:s');
    final left = tmp.listSync(recursive: true).whereType<File>();
    expect(left, isEmpty);
  });
}
