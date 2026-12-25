// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/barechat/agent_hub_no_copy
// purpose: The device keeps no copy of the hub's texts: a marker in them is in
//   no SharedPreferences value and no log file after a conversation with the
//   agent and a restart, and old records lose theirs when they are read.
// END_AI_HEADER
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/fake_hub_core.dart';
import 'agent_fake_core.dart';
import 'pump_until.dart';
import 'support/finders.g.dart';
import 'support/memory_records.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

const _mark = 'ZZ-HUB-MARK';

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{'agent_api_key_v1': 'sk-test-fake'};
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => m[key];
}

Map<String, Object?> _use(String id, String name, Map<String, Object?> input) =>
    {'type': 'tool_use', 'id': id, 'name': name, 'input': input};

/// A model that answers each request with the next of [replies].
AgentClient _model(List<List<Map<String, Object?>>> replies) {
  var at = 0;
  return AgentClient(
    fakeCore(
      MockClient(
        (_) async => http.Response(
          jsonEncode({'content': replies[at++], 'stop_reason': 'end_turn'}),
          200,
        ),
      ),
    ),
  );
}

/// What the texts inside [of] say.
List<String> _textsIn(WidgetTester t, Finder of) => [
  for (final w in t.widgetList<Text>(
    find.descendant(of: of, matching: find.byType(Text)),
  ))
    w.data ?? w.textSpan?.toPlainText() ?? '',
];

/// Everything on the screen that is written as text.
String _allText(WidgetTester t) => [
  for (final w in t.allWidgets)
    if (w is RichText)
      w.text.toPlainText()
    else if (w is EditableText)
      w.controller.text,
].join('\n');

BCGlyph? _outcome(WidgetTester t, int step) => t
    .widget<BCIcon>(
      find.descendant(
        of: AgentChatFinders.agentToolOutcomeByKey(step),
        matching: find.byType(BCIcon),
      ),
    )
    .glyph;

Future<String> _prefsDump() async {
  final p = await SharedPreferences.getInstance();
  return [for (final k in p.getKeys()) '$k=${p.get(k)}'].join('\n');
}

Future<void> _open(WidgetTester t, AgentChatView view) async {
  await t.pumpWidget(const SizedBox());
  await t.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: view,
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AgentStore.forgetLiveTexts();
  });
  tearDown(AgentLog.reset);

  testWidgets('a hub text is shown while the app runs and is written nowhere', (
    t,
  ) async {
    t.view.physicalSize = const Size(900, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final logs = (await t.runAsync(
      () => Directory.systemTemp.createTemp('hub_no_copy'),
    ))!;
    addTearDown(() => logs.deleteSync(recursive: true));
    await t.runAsync(() => AgentLog.start(logs.path));

    final hub = FakeHub()
      ..tasks.add({'id': 't1', 'title': '$_mark old', 'project': 'home', 'closed': false});
    final core = HubCore(
      directory: () async => '/app-data/hub',
      keys: hub.keys,
      invoke: (symbol, args) async =>
          symbol == 'barechat_hub_call' && args[0] == 'task_set'
          ? jsonEncode({'error': 'cannot retitle $_mark old'})
          : await hub.invoke(symbol, args),
    );
    final secure = _MemSecure();
    final id = AgentStore.newId();
    AgentChatView view() => AgentChatView(
      client: _model([
        [_use('a', HubToolNames.taskList, {})],
        [_use('b', HubToolNames.taskAdd, {'title': '$_mark new'})],
        [_use('c', HubToolNames.taskSet, {'id': 't1', 'title': '$_mark set'})],
        [
          {'type': 'text', 'text': 'done'},
        ],
      ]),
      store: AgentStore(secure: secure),
      conversationId: id,
      extraTools: HubAgentTools(core: core).load,
    );

    await _open(t, view());
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'look at the hub');
    await t.pump();
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    for (var confirm = 0; confirm < 2; confirm++) {
      await t.pump();
      await pumpUntil(t, () => t.any(find.byKey(AgentChatKeys.agentConfirmSend)));
      await t.tap(find.byKey(AgentChatKeys.agentConfirmSend));
    }
    await t.pumpAndSettle();

    void shown() {
      expect(AgentChatFinders.agentToolRow, findsNWidgets(3));
      String row(int step) =>
          _textsIn(t, AgentChatFinders.agentToolRowByKey(step)).join('\n');
      expect(row(0), contains('$_mark old'));
      expect(row(1), contains('t2'));
      expect(row(2), contains('cannot retitle $_mark'));
    }

    shown();
    // Written without them in the first place, before anything reads it back.
    expect(await _prefsDump(), isNot(contains(_mark)));
    // Leaving the chat and coming back, the app still running.
    await _open(t, view());
    shown();

    // A restart: nothing but what was written is left.
    AgentStore.forgetLiveTexts();
    await _open(t, view());
    expect(_allText(t), contains('look at the hub'));
    expect(_allText(t), contains('done'));
    expect(AgentChatFinders.agentToolRow, findsNWidgets(3));
    expect(_allText(t), isNot(contains(_mark)));
    for (final (step, name, object, icon) in [
      (0, HubToolNames.taskList, null, BCIcons.checkCircle),
      (1, HubToolNames.taskAdd, 't2', BCIcons.checkCircle),
      (2, HubToolNames.taskSet, 't1', BCIcons.alert),
    ]) {
      expect(_textsIn(t, AgentChatFinders.agentToolNameByKey(step)), [name]);
      if (object == null) {
        expect(AgentChatFinders.agentToolObjectByKey(step), findsNothing);
      } else {
        expect(_textsIn(t, AgentChatFinders.agentToolObjectByKey(step)), [object]);
      }
      expect(_outcome(t, step), icon);
    }

    expect(await _prefsDump(), isNot(contains(_mark)));
    await t.runAsync(AgentLog.reset);
    final written = [
      for (final f in logs.listSync(recursive: true).whereType<File>())
        f.readAsStringSync(),
    ].join();
    expect(written, contains('"refused"'), reason: 'the log was written');
    expect(written, isNot(contains(_mark)));
  });

  test('old records lose the hub texts when read; the rest stays', () async {
    Map<String, Object?> step(String tool, String text) => {
      'role': 'tool',
      'text': text,
      'tool': tool,
    };
    final old = [
      {'role': 'user', 'text': 'my question'},
      step('hub_task_add', '{"id":"t7"}'),
      step('hub_task_list', '{"items":[{"title":"$_mark listed"}]}'),
      step('hub_inbox', '$_mark from the hubd server'),
      step('read_room', 'kept room text'),
      // Another server's tool, whatever its name begins with.
      {...step('hub_like', 'kept foreign text'), 'source': 'mcp'},
      {'role': 'assistant', 'text': 'my answer'},
    ];
    const id = 'c1';
    SharedPreferences.setMockInitialValues({
      'agent_chats_v1': jsonEncode([
        {'id': id, 'session': id, 'title': 'my question', 'preview': 'my answer', 'updated': 1},
      ]),
      'agent_history_v1.$id': jsonEncode(old),
      // A copy kept aside of a list with an entry that cannot be read.
      'agent_history_v1.c2.unreadable': jsonEncode([step('hub_task_list', _mark), 5]),
    });
    final store = AgentStore(secure: _MemSecure());
    final read = await store.loadConversationHistory(id);
    expect(await _prefsDump(), isNot(contains(_mark)));
    expect(
      [for (final m in read) if (m.role != 'tool') m.text],
      ['my question', 'my answer'],
    );
    expect(
      [for (final m in read) if (m.role == 'tool') (m.toolName, m.text, m.objectId)],
      [
        ('hub_task_add', '', 't7'),
        ('hub_task_list', '', null),
        ('hub_inbox', '', null),
        ('read_room', 'kept room text', null),
        ('hub_like', 'kept foreign text', null),
      ],
    );
    expect(read[1].refused, isNull, reason: 'the old record did not say');
    final records = (DeviceRecords.instance as MemoryRecords).data;
    expect('$records', isNot(contains(_mark)));
    expect(
      records[DeviceRecords.unreadableKind]!['agent_history_v1.c2.unreadable'],
      contains(',5]'),
    );
  });

  test('a step of another server keeps its text', () {
    const m = AgentMessage('tool', 'their answer', toolName: 'x', source: AgentToolSource.mcp);
    expect(m.toJson()['text'], 'their answer');
  });
}
