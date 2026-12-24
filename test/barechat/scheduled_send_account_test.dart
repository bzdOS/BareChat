// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A message scheduled from one account is sent by that account only. Under
// another one it waits; one saved without an account waits for the person.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/scheduled_send_usecase.dart';

class _Facade implements BareChatBackend {
  String? me = '@a:localhost';
  bool refuse = false;
  final sent = <String>[];
  final asked = <String>[];
  final aborted = <String>[];
  Object? failed;
  bool member = true;

  @override
  Future<String> abortPendingSend(String roomId, String txnId) async {
    aborted.add(txnId);
    return 'aborted';
  }

  @override
  bool get hasSynced => true;
  @override
  List<BCRoom> get rooms => [
    if (member) BCRoom('!r', membership: BCMembership.join),
  ];

  @override
  String? get userId => me;
  @override
  bool get isLoggedIn => me != null;
  @override
  Future<String?> sendMessageOnce(
    String roomId,
    String content,
    String transactionId,
  ) async {
    asked.add(transactionId);
    if (failed != null) throw failed!;
    if (refuse) throw Exception('offline');
    sent.add('$me ${(jsonDecode(content) as Map)['body']}');
    return r'$e';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<List<String>> _stored() async =>
    (await SharedPreferences.getInstance()).getStringList(
      'scheduled_messages',
    ) ??
    const [];

String _entry(String text, {String? account}) => jsonEncode({
  'id': text,
  'roomId': '!r',
  'text': text,
  'sendAtMs': 1,
  if (account != null) 'account': account,
});

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  test('due under another account it waits for its own', () async {
    SharedPreferences.setMockInitialValues({
      'scheduled_messages': [_entry('from b', account: '@b:localhost')],
    });
    final facade = _Facade();
    final queue = ScheduledSendUseCase(facade);
    await queue.init();
    await _settle();
    expect(facade.sent, isEmpty);
    expect(queue.forRoom('!r').single.account, '@b:localhost');
    expect(queue.sendsNow(queue.forRoom('!r').single), isFalse);
    queue.dispose();

    facade.me = '@b:localhost';
    final later = ScheduledSendUseCase(facade);
    await later.init();
    await _settle();
    expect(facade.sent, ['@b:localhost from b']);
    expect(await _stored(), isEmpty);
    later.dispose();
  });

  test('one without an account is sent only when the person says', () async {
    SharedPreferences.setMockInitialValues({
      'scheduled_messages': [_entry('old')],
    });
    final facade = _Facade();
    final queue = ScheduledSendUseCase(facade);
    await queue.init();
    await _settle();
    expect(facade.sent, isEmpty);
    expect(await _stored(), hasLength(1));

    await queue.sendFromOpenAccount('old');
    expect(facade.sent, ['@a:localhost old']);
    expect(await _stored(), isEmpty);
    queue.dispose();
  });

  test('a send that fails stays queued', () async {
    SharedPreferences.setMockInitialValues({
      'scheduled_messages': [_entry('kept', account: '@a:localhost')],
    });
    final facade = _Facade()..refuse = true;
    final queue = ScheduledSendUseCase(facade);
    await queue.init();
    await _settle();
    expect(queue.forRoom('!r'), hasLength(1));
    expect(await _stored(), hasLength(1));
    queue.dispose();
  });

  test('one the core holds leaves the queue, under one id', () async {
    SharedPreferences.setMockInitialValues({
      'scheduled_messages': [_entry('held', account: '@a:localhost')],
    });
    final facade = _Facade()..failed = const MessageQueuedException('bc-held');
    final queue = ScheduledSendUseCase(facade);
    await queue.init();
    await _settle();
    expect(facade.asked, ['bc-held']);
    expect(await _stored(), isEmpty);
    queue.dispose();
  });

  test('a refusal for good is shown and not asked again', () async {
    SharedPreferences.setMockInitialValues({
      'scheduled_messages': [_entry('no', account: '@a:localhost')],
    });
    final facade = _Facade()
      ..failed = const MessageFailedException('bc-no', 'no permission');
    final queue = ScheduledSendUseCase(facade);
    await queue.init();
    await _settle();
    expect(queue.forRoom('!r').single.failure, 'no permission');
    expect(facade.aborted, ['bc-no']);
    expect((jsonDecode((await _stored()).single) as Map)['failure'], isNotNull);
    queue.dispose();

    final next = ScheduledSendUseCase(facade);
    await next.init();
    await _settle();
    expect(facade.asked, hasLength(1));
    facade.failed = null;
    await next.retry('no');
    expect(facade.asked.last, 'bc-no-1');
    expect(await _stored(), isEmpty);
    next.dispose();
  });

  test('a room the account left is a refusal for good', () async {
    SharedPreferences.setMockInitialValues({
      'scheduled_messages': [_entry('gone', account: '@a:localhost')],
    });
    final facade = _Facade()
      ..refuse = true
      ..member = false;
    final queue = ScheduledSendUseCase(facade);
    await queue.init();
    await _settle();
    expect(queue.forRoom('!r').single.failure, isNotNull);
    queue.dispose();
  });

  test('the pause between attempts doubles and stops at an hour', () {
    expect([1, 2, 3].map((n) => ScheduledSendUseCase.pauseAfter(n).inSeconds), [
      15,
      30,
      60,
    ]);
    expect(ScheduledSendUseCase.pauseAfter(40), const Duration(hours: 1));
  });

  test('an account that leaves takes its own queue and no other', () async {
    SharedPreferences.setMockInitialValues({
      'scheduled_messages': [
        _entry('a', account: '@a:localhost'),
        _entry('b', account: '@b:localhost'),
        _entry('old'),
      ],
    });
    final queue = ScheduledSendUseCase(_Facade()..me = null);
    await queue.forgetAccount('@a:localhost');
    expect((await _stored()).map((s) => (jsonDecode(s) as Map)['text']), [
      'b',
      'old',
    ]);
    queue.dispose();
  });
}
