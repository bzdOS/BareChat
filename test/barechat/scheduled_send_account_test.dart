// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A message scheduled from one account is sent by that account only. Under
// another one it waits; one saved without an account waits for the person.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/scheduled_send_usecase.dart';

class _Facade implements BareChatBackend {
  String? me = '@a:localhost';
  bool refuse = false;
  final sent = <String>[];

  @override
  String? get userId => me;
  @override
  bool get isLoggedIn => me != null;
  @override
  Future<String?> sendMessage(
    String roomId,
    String content, {
    String? sendToken,
  }) async {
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
