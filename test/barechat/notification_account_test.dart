// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A reply from a notification goes from the account the notification was shown
// to, or not at all.

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/unsent_reply.dart';
import 'package:barechat/barechat/app/account_store_path.dart';
import 'package:barechat/barechat/app/notification_target.dart';
import 'package:barechat/barechat/app/push_usecase.dart';
import 'package:barechat/barechat/barechat_backend.dart';

class _Facade implements BareChatBackend {
  final sent = <String>[];

  @override
  String? get userId => '@a:localhost';
  @override
  Future<String?> sendTextMessage(
    String roomId,
    String text, {
    String? sendToken,
  }) async {
    sent.add(text);
    return r'$e';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

NotificationResponse _reply(String payload, String text) =>
    NotificationResponse(
      notificationResponseType:
          NotificationResponseType.selectedNotificationAction,
      actionId: 'reply',
      payload: payload,
      input: text,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // A sent reply takes its notification down; give that call somewhere to go.
  setUpAll(AndroidFlutterLocalNotificationsPlugin.registerWith);
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (_) async => null,
        ),
  );

  test('the payload keeps the account and reads the old forms', () {
    final full = NotificationTarget.parse(
      const NotificationTarget('!r', account: '@b:x').payload,
    )!;
    expect([full.roomId, full.eventId, full.account], ['!r', null, '@b:x']);
    final old = NotificationTarget.parse(r'!r|$e')!;
    expect([old.roomId, old.eventId, old.account], ['!r', r'$e', null]);
  });

  test('an unsent reply is not written to preferences', () async {
    SharedPreferences.setMockInitialValues({});
    AccountDrafts.clear();
    await keepUnsentReply(
      const NotificationTarget('!r', account: '@b:localhost'),
      'private words',
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);
    await takeUnsentReplies();
    expect(AccountDrafts.of('@b:localhost', '!r'), 'private words');
    AccountDrafts.clear();
    expect(await takeUnsentReplies(), isFalse);
  });

  test('replies kept by 0.7.1 in preferences move and stay drafts', () async {
    SharedPreferences.setMockInitialValues({
      'unsent_replies': [
        '["@b:localhost","!r","first"]',
        '["@c:localhost","!r","gone with its account"]',
      ],
    });
    AccountDrafts.clear();
    await forgetUnsentReplies('@c:localhost');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);
    expect((await DeviceRecords.instance.list('unsent_reply')).length, 1);
    await takeUnsentReplies();
    expect(AccountDrafts.of('@b:localhost', '!r'), 'first');
    expect(AccountDrafts.of('@c:localhost', '!r'), isEmpty);
  });

  test('a reply to another account\'s notification is not sent', () async {
    SharedPreferences.setMockInitialValues({});
    AccountDrafts.clear();
    final facade = _Facade();
    final opened = <String>[];
    final push = PushUseCase(facade)
      ..onNotificationTap = (room, event) => opened.add(room);
    push.handleNotificationResponse(_reply('!r||@b:localhost', 'for b'));
    for (var i = 0; i < 200 && opened.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(facade.sent, isEmpty);
    expect(opened, ['!r']);
    // The text is not lost: it waits as that account's draft.
    await takeUnsentReplies();
    expect(AccountDrafts.of('@b:localhost', '!r'), 'for b');
    push.handleNotificationResponse(_reply('!r||@a:localhost', 'for a'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(facade.sent, ['for a']);
  });

  test(
    'with the app closed the store is the notification account\'s',
    () async {
      SharedPreferences.setMockInitialValues({
        'accounts': [
          '@a:localhost\u0001h\u0001/d/a.db',
          '@b:localhost\u0001h\u0001/d/b.db',
        ],
        'active_account': 0,
      });
      expect(await notificationDbPath('/d', '@b:localhost'), '/d/b.db');
      expect(await notificationDbPath('/d', '@gone:localhost'), isNull);
      expect(await notificationDbPath('/d', null), isNull);
    },
  );
}
