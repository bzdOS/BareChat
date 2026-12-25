// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// What the user wrote or did lives in the device records, not in preferences:
// the values of 0.7.0 move there once and nothing is lost or doubled when the
// move stops half way; records that cannot be reached erase nothing.
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/mcp/mcp_config_store.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_list_entry.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/features/download_history.dart';
import 'package:barechat/barechat/features/sent_file_history.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentChatKeys, AgentListEntryKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_records.dart';

/// The content of an install of 0.7.0.
Map<String, Object> _old() => {
  'agent_chats_v1': jsonEncode([
    {
      'id': 'c1',
      'session': 's1',
      'title': 'secret title',
      'preview': 'secret reply',
      'updatedAt': 5,
    },
  ]),
  'agent_history_v1.c1': jsonEncode([
    const AgentMessage('user', 'secret question').toJson(),
    const AgentMessage('assistant', 'secret reply').toJson(),
  ]),
  'agent_selection_v1.s1': jsonEncode({'provider': 'zai', 'model': 'glm-4.6'}),
  'agent_reminders_v1': jsonEncode([
    {'title': 'secret errand', 'time': '2031-01-01T10:00:00.000Z'},
  ]),
  'download_history': [
    jsonEncode({
      'path': '/d/b',
      'filename': 'b',
      'mimeType': '',
      'savedAtMs': 2,
    }),
    jsonEncode({
      'path': '/d/a',
      'filename': 'a',
      'mimeType': '',
      'savedAtMs': 1,
    }),
  ],
  'sent_file_history': [
    jsonEncode({
      'path': '/s/a',
      'filename': 'a',
      'mimeType': '',
      'sentAtMs': 1,
    }),
  ],
  'contact_nicknames': ['@bob:example.org secret nickname'],
  'agent_mcp_stdio_command': 'secret-command',
  'agent_mcp_stdio_args': '--token secret-token',
  // A setting: stays.
  'agent_provider_v1': 'zai',
};

/// Reads everything through the stores, as the screens do.
Future<String> _everything() async {
  final agent = AgentStore();
  final chats = await agent.loadConversations();
  final state = AppState();
  await state.init();
  await state.nicknamesLoaded;
  return [
    for (final c in chats) '${c.id} ${c.title}',
    for (final m in await agent.loadConversationHistory('c1')) m.text,
    (await agent.loadChatSelection('s1')).model,
    for (final r in await ReminderStore().load()) r.title,
    for (final e in await DownloadHistory.list()) e.path,
    for (final e in await SentFileHistory.list()) e.path,
    state.nicknameFor('@bob:example.org'),
  ].join('|');
}

const _all =
    'c1 secret title|secret question|secret reply|glm-4.6|secret errand|/d/b|/d/a|/s/a|secret nickname';

/// Stops at the [at]th call from now, once.
class _Stops extends MemoryRecords {
  int at = -1;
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

  void _count() {
    if (at-- == 0) throw const RecordsUnavailableException('stopped');
  }
}

class _Keys implements StoreKeyService {
  String? stored;
  bool fails = false;
  int made = 0;
  @override
  Future<String?> existing(
    String dbPath, {
    Duration budget = kStoreKeyBudget,
  }) async {
    if (fails) throw StoreKeyUnavailableException(null, timedOut: false);
    return stored;
  }

  @override
  Future<String> obtain(
    String dbPath, {
    String Function(int n)? randomB64,
    Duration budget = kStoreKeyBudget,
  }) async {
    if (fails) throw StoreKeyUnavailableException(null, timedOut: false);
    made++;
    return stored ??= 'made-key';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: home,
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(_old());
    FlutterSecureStorage.setMockInitialValues({'agent_api_key_zai': 'k'});
  });

  test(
    'the content of 0.7.0 moves and preferences keep settings only',
    () async {
      expect(await _everything(), _all);
      final mcp = await McpConfigStore.load();
      expect(mcp.command, 'secret-command');
      expect(mcp.args, ['--token', 'secret-token']);
      final p = await SharedPreferences.getInstance();
      expect(
        [for (final k in p.getKeys()) '$k=${p.get(k)}'].join(),
        isNot(contains('secret')),
      );
      expect(p.getString('agent_provider_v1'), 'zai');
      // Again, as after the next start: the same, nothing doubled.
      expect(await _everything(), _all);
    },
  );

  test(
    'a move stopped at any step loses nothing and doubles nothing',
    () async {
      var stopped = true;
      for (var step = 0; stopped; step++) {
        expect(step, lessThan(200));
        SharedPreferences.setMockInitialValues(_old());
        final records = _Stops();
        DeviceRecords.instance = records;
        records.at = step;
        try {
          await _everything();
        } on RecordsUnavailableException {
          // Where the app would show that the records are out of reach.
        }
        stopped = records.at < 0;
        records.at = -1;
        expect(await _everything(), _all, reason: 'stopped at step $step');
      }
    },
  );

  test(
    'after the write and before the erase the records are the newer copy',
    () async {
      final agent = AgentStore();
      await agent.loadConversations();
      await agent.saveConversation('c1', 's1', const [
        AgentMessage('user', 'newer'),
      ]);
      // The old values and the mark of a move that did not reach the erase.
      final p = await SharedPreferences.getInstance();
      await p.setString(
        'agent_history_v1.c1',
        _old()['agent_history_v1.c1']! as String,
      );
      await DeviceRecords.instance.apply([RecordOp.put('moved', 'agent', '1')]);
      expect((await agent.loadConversationHistory('c1')).single.text, 'newer');
      expect(p.containsKey('agent_history_v1.c1'), isFalse);
    },
  );

  test(
    'records out of reach: nothing is erased, the next call works',
    () async {
      final records = DeviceRecords.instance as MemoryRecords;
      records.failure = 'no_key';
      final agent = AgentStore();
      await expectLater(
        agent.loadConversations(),
        throwsA(isA<RecordsUnavailableException>()),
      );
      await expectLater(
        agent.saveConversation('n', 'n', const [AgentMessage('user', 'x')]),
        throwsA(isA<RecordsUnavailableException>()),
      );
      expect(await DownloadHistory.list(), isEmpty);
      await DownloadHistory.record('/d/c', 'c', '');
      final p = await SharedPreferences.getInstance();
      expect(p.getKeys(), _old().keys.toSet());
      expect(records.data, isEmpty);
      records.failure = null;
      expect((await agent.loadConversations()).single.id, 'c1');
    },
  );

  test('a conversation is written message by message', () async {
    final records = DeviceRecords.instance as MemoryRecords;
    final agent = AgentStore();
    const said = [
      AgentMessage('user', 'one'),
      AgentMessage('assistant', 'two'),
    ];
    await agent.saveConversation('n', 'n', said);
    records.writes.clear();
    await agent.saveConversation('n', 'n', [
      ...said,
      const AgentMessage('user', 'three'),
    ]);
    expect(
      [
        for (final w in records.writes)
          if (w[1] == 'agent_msg.n') w[2],
      ],
      ['000002'],
    );
  });

  group('the key of the database', () {
    late Directory dir;
    late _Keys keys;
    late List<String> sent;
    String answer = '{"ok":[[]]}';

    CoreDeviceRecords core({bool noKeyring = false}) => CoreDeviceRecords(
      directory: () async => dir.path,
      keys: keys,
      noKeyring: () => noKeyring,
      invoke: (symbol, args) async {
        sent.add((jsonDecode(args[1]) as Map)['key'] as String);
        return answer;
      },
    );

    setUp(() {
      dir = Directory.systemTemp.createTempSync('records');
      keys = _Keys();
      sent = [];
      answer = '{"ok":[[]]}';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    void database() => File('${dir.path}/local.sqlite3').writeAsStringSync('');

    test('a new database gets a new key', () async {
      await core().list('k');
      expect(sent, ['made-key']);
    });

    test('a database whose key is gone gets no new one and says so', () async {
      database();
      answer = '{"error":"no_key"}';
      final records = core();
      await expectLater(
        records.list('k'),
        throwsA(
          isA<RecordsUnavailableException>().having(
            (e) => e.reason,
            'reason',
            'no_key',
          ),
        ),
      );
      expect(keys.made, 0);
      expect(sent, ['']);
      expect(records.unavailable.value, isTrue);
      // The storage answers again: the same object tries again.
      keys.stored = 'the-key';
      answer = '{"ok":[[]]}';
      await records.list('k');
      expect(sent.last, 'the-key');
      expect(records.unavailable.value, isFalse);
    });

    test('a locked storage does not open anything without a key', () async {
      keys.fails = true;
      await expectLater(
        core().list('k'),
        throwsA(isA<RecordsUnavailableException>()),
      );
      expect(sent, isEmpty);
      await core(noKeyring: true).list('k');
      expect(sent, ['']);
    });

    test('a file with nothing in it gets a key, never a plain database', () async {
      database();
      final asked = <Map>[];
      final records = CoreDeviceRecords(
        directory: () async => dir.path,
        keys: keys,
        noKeyring: () => false,
        invoke: (symbol, args) async {
          asked.add(jsonDecode(args[1]) as Map);
          return asked.last['key'] == '' ? '{"error":"new"}' : '{"ok":[[]]}';
        },
      );
      await records.list('k');
      expect([for (final a in asked) a['key']], ['', 'made-key']);
      expect([for (final a in asked) a['plain']], [false, false]);
    });

    test('with no answer from the storage nothing is put aside', () async {
      database();
      keys.fails = true;
      answer = '{"error":"no_key"}';
      final records = core(noKeyring: true);
      await expectLater(
        records.startOver(),
        throwsA(isA<RecordsUnavailableException>().having((e) => e.keyLost, 'keyLost', isFalse)),
      );
      expect(File('${dir.path}/local.sqlite3').existsSync(), isTrue);
    });
  });

  test(
    'the core keeps the records sealed and another start reads them',
    () async {
      final dir = Directory.systemTemp.createTempSync('records-core');
      addTearDown(() => dir.deleteSync(recursive: true));
      final keys = _Keys()..stored = base64Encode(List.filled(32, 7));
      CoreDeviceRecords start() => CoreDeviceRecords(
        directory: () async => dir.path,
        keys: keys,
        noKeyring: () => false,
      );
      await start().apply([RecordOp.put('k', 'a', 'secret words')]);
      expect(await start().list('k'), {'a': 'secret words'});
      final disk = latin1.decode(
        File('${dir.path}/local.sqlite3').readAsBytesSync(),
      );
      expect(disk, isNot(contains('secret words')));
      keys.stored = null;
      await expectLater(
        start().apply([RecordOp.clear('k')]),
        throwsA(
          isA<RecordsUnavailableException>().having(
            (e) => e.reason,
            'reason',
            'no_key',
          ),
        ),
      );
      keys.stored = base64Encode(List.filled(32, 7));
      expect(await start().list('k'), {'a': 'secret words'});
      // Records that open are left where they are.
      await start().startOver();
      expect(await start().list('k'), {'a': 'secret words'});
      // Another key: starting over keeps the old file beside, whole.
      final old = File('${dir.path}/local.sqlite3').readAsBytesSync();
      keys.stored = base64Encode(List.filled(32, 9));
      await start().startOver();
      expect(await start().list('k'), isEmpty);
      final aside = dir.parent.listSync().whereType<Directory>().singleWhere(
        (d) => d.path.startsWith('${dir.path}.aside-'),
      );
      addTearDown(() => aside.deleteSync(recursive: true));
      expect(File('${aside.path}/local.sqlite3').readAsBytesSync(), old);
    },
  );

  testWidgets(
    'out of reach: the list and the chat say so, and try again on return',
    (t) async {
      final records = DeviceRecords.instance as MemoryRecords;
      records.failure = 'no_key';
      await t.pumpWidget(
        _app(
          AgentChatView(
            store: AgentStore(),
            conversationId: 'c1',
            tools: ToolRegistry(const []),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byKey(AgentChatKeys.agentStoreUnavailable), findsOneWidget);
      records.failure = null;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.byKey(AgentChatKeys.agentStoreUnavailable), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == 'secret reply',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('starting over is offered for a lost key only, and asks first', (t) async {
    final records = DeviceRecords.instance as MemoryRecords;
    Future<void> open(String why) async {
      records.failure = why;
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_app(AgentChatView(store: AgentStore(), tools: ToolRegistry(const []))));
      await t.pumpAndSettle();
      expect(find.byKey(AgentChatKeys.agentStoreUnavailable), findsOneWidget);
    }

    for (final why in ['storage', 'StoreKeyUnavailableException', 'core']) {
      await open(why);
      expect(find.byKey(AgentChatKeys.agentStartOver), findsNothing, reason: why);
    }
    await open('wrong_key');
    await t.tap(find.byKey(AgentChatKeys.agentStartOver));
    await t.pumpAndSettle();
    await t.tap(find.byType(TextButton).first);
    await t.pumpAndSettle();
    expect(records.failure, 'wrong_key');
  });

  testWidgets('out of reach: the chat list has one row that says so', (
    t,
  ) async {
    final records = DeviceRecords.instance as MemoryRecords;
    records.failure = 'no_key';
    await t.pumpWidget(
      _app(Scaffold(body: AgentListEntry(store: AgentStore()))),
    );
    await t.pumpAndSettle();
    expect(find.byKey(AgentListEntryKeys.agentListUnavailable), findsOneWidget);
    records.failure = null;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.byKey(AgentListEntryKeys.agentListUnavailable), findsNothing);
  });
}
