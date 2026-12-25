// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Scheduled messages and unsent replies are records of their account: what
// 0.7.0 left moves out of the preferences once, an account whose key is not
// given keeps what it has, and signing out takes it away.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/account_records.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/notification_target.dart';
import 'package:barechat/barechat/app/unsent_reply.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/scheduled_send_usecase.dart';

import 'support/memory_records.dart';

class _Facade implements BareChatBackend {
  String? me = '@a:x';
  final sent = <String>[];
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
    sent.add('$me ${(jsonDecode(content) as Map)['body']}');
    return r'$e';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The process ends at the call [at] counts down to.
class _Dies extends MemoryRecords {
  _Dies(this.left);
  final List<int> left;
  void _count() {
    if (left[0]-- == 0) throw StateError('the process ended');
  }

  @override
  Future<Map<String, String>> list(String kind) async {
    _count();
    return super.list(kind);
  }

  @override
  Future<void> apply(List<List<String>> ops) async {
    _count();
    return super.apply(ops);
  }
}

const _later = 4102444800000;

String _entry(String id, {String? account, int at = _later}) => jsonEncode({
  'id': id,
  'roomId': '!r',
  'text': id,
  'sendAtMs': at,
  if (account != null) 'account': account,
});

/// Accounts and two messages as 0.7.0 wrote them.
Map<String, Object> _from070() => {
  ..._accounts(),
  'scheduled_messages': [_entry('one'), _entry('two')],
};

Map<String, Object> _accounts() => {
  'accounts': ['@a:x\u0001h\u0001/d/a.db', '@b:x\u0001h\u0001/d/b.db'],
};

MemoryRecords _of(String path) => AccountRecords.at(path) as MemoryRecords;

Future<List<String>?> _left() async =>
    (await SharedPreferences.getInstance()).getStringList('scheduled_messages');

Future<ScheduledSendUseCase> _queue(_Facade facade) async {
  final queue = ScheduledSendUseCase(facade);
  addTearDown(queue.dispose);
  await queue.init();
  return queue;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(_from070());
    AccountDrafts.clear();
  });

  group('scheduled messages of 0.7.0', () {
    test(
      'move to the device and wait for the person to name an account',
      () async {
        final facade = _Facade();
        final queue = await _queue(facade);
        expect(queue.pending.map((m) => m.id), ['one', 'two']);
        expect(queue.pending.map((m) => m.account), [null, null]);
        expect(await _left(), isNull);
        expect(facade.sent, isEmpty);
        await queue.sendFromOpenAccount('one');
        expect(
          (await DeviceRecords.instance.list('scheduled_unclaimed')).keys,
          ['two'],
        );
      },
    );

    test(
      'stay in the preference while the device records have no key',
      () async {
        (DeviceRecords.instance as MemoryRecords).failure = 'no_key';
        final queue = await _queue(_Facade());
        expect(queue.pending, isEmpty);
        expect(queue.unavailable, {''});
        expect(await _left(), hasLength(2));

        (DeviceRecords.instance as MemoryRecords).failure = null;
        await queue.load();
        expect(queue.unavailable, isEmpty);
        expect(queue.pending, hasLength(2));
        expect(await _left(), isNull);
      },
    );

    test('lose and double nothing when the process ends at any step', () async {
      var steps = 0;
      for (var stopped = true; stopped; steps++) {
        SharedPreferences.setMockInitialValues(_from070());
        AccountRecords.reset();
        final left = [steps];
        DeviceRecords.instance = _Dies(left);
        try {
          await _queue(_Facade());
          stopped = false;
        } on StateError {
          stopped = true;
        }
        left[0] = 1 << 30;
        final queue = await _queue(_Facade());
        expect(queue.pending.map((m) => m.id), [
          'one',
          'two',
        ], reason: 'stopped at step $steps');
        expect(await _left(), isNull, reason: 'stopped at step $steps');
      }
      expect(steps, greaterThan(3));
    });
  });

  test('a due message waits for its own account to be the open one', () async {
    SharedPreferences.setMockInitialValues(_accounts());
    await _of('/d/b.db').apply([
      RecordOp.put('scheduled', 'b', _entry('b', account: '@b:x', at: 1)),
    ]);
    final facade = _Facade();
    final queue = await _queue(facade);
    await pumpEventQueue();
    expect(facade.sent, isEmpty);
    expect(queue.pending.single.id, 'b');
    facade.me = '@b:x';
    await queue.retry('b');
    expect(facade.sent, ['@b:x b']);
    expect(await _of('/d/b.db').list('scheduled'), isEmpty);
  });

  test('nothing is queued when it cannot be written', () async {
    SharedPreferences.setMockInitialValues(_accounts());
    final queue = await _queue(_Facade());
    _of('/d/a.db').failure = 'no_key';
    await expectLater(
      queue.schedule('!r', 'x', DateTime(2100)),
      throwsA(isA<RecordsUnavailableException>()),
    );
    expect(queue.pending, isEmpty);
  });

  group('an unsent reply', () {
    const target = NotificationTarget('!r', account: '@b:x');

    setUp(() => SharedPreferences.setMockInitialValues(_accounts()));

    void restart() {
      AccountDrafts.clear();
      forgetTakenReplies();
    }

    test('is a draft until it is sent or erased', () async {
      await keepUnsentReply(target, 'words');
      expect(await _of('/d/b.db').list('unsent_reply'), hasLength(1));
      expect(await takeUnsentReplies(), isTrue);
      expect(await takeUnsentReplies(), isFalse);
      expect(AccountDrafts.of('@b:x', '!r'), 'words');

      restart();
      expect(await takeUnsentReplies(), isTrue);
      expect(AccountDrafts.of('@b:x', '!r'), 'words');

      await dropTakenReplies('@b:x', '!r');
      expect(await _of('/d/b.db').list('unsent_reply'), isEmpty);
      restart();
      expect(await takeUnsentReplies(), isFalse);
    });

    test('is only shown while its account has no key', () async {
      _of('/d/b.db').failure = 'no_key';
      await keepUnsentReply(target, 'words');
      expect(_of('/d/b.db').data, isEmpty);
      expect((DeviceRecords.instance as MemoryRecords).data, isEmpty);
      expect((await SharedPreferences.getInstance()).getKeys(), {'accounts'});
    });
  });

  group('the store of an account', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('acct'));
    tearDown(() => dir.delete(recursive: true));

    test('is given no key and no file it does not have', () async {
      var asked = 0;
      final sent = <String>[];
      final records = CoreDeviceRecords(
        directory: () async => dir.path,
        storeKey: (_) async {
          asked++;
          throw const RecordsUnavailableException('no_key');
        },
        invoke: (symbol, args) async {
          sent.add(args[1]);
          return '{"ok":[]}';
        },
      );
      expect(await records.list('scheduled'), isEmpty);
      expect(asked, 0);
      await expectLater(
        records.apply([RecordOp.put('scheduled', '1', 'x')]),
        throwsA(isA<RecordsUnavailableException>()),
      );
      await records.startOver();
      expect(sent, isEmpty);
      expect(dir.listSync(), isEmpty);
    });

    test('is emptied of records on sign-out', () async {
      for (final name in ['local.sqlite3', 'local.sqlite3-wal', 'other']) {
        File('${dir.path}/$name').writeAsStringSync('x');
      }
      await AccountRecords.erase(dir.path);
      expect(dir.listSync().map((f) => f.uri.pathSegments.last), ['other']);
    });

    test('that moved takes what waits to be sent with it', () async {
      await _of('/old').apply([
        RecordOp.put('scheduled', '1', 's'),
        RecordOp.put('unsent_reply', '2', 'u'),
      ]);
      expect(await AccountRecords.carry('/old', '/new'), isTrue);
      expect((await _of('/new').list('scheduled')), {'1': 's'});
      expect((await _of('/new').list('unsent_reply')), {'2': 'u'});
      _of('/old').failure = 'storage';
      expect(await AccountRecords.carry('/old', '/new'), isFalse);
    });
  });
}
