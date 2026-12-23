import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatKeys;

import 'agent_reminders_fakes.dart';
import 'agent_fake_core.dart';

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{};
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => m[key];
}

http.Response _toolUse(String id, String name, Map input) => http.Response(
  jsonEncode({
    'stop_reason': 'tool_use',
    'content': [
      {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
    ],
  }),
  200,
);

http.Response _text(String t) => http.Response(
  jsonEncode({
    'content': [
      {'type': 'text', 'text': t},
    ],
  }),
  200,
);

class _Env {
  final sent = <(String, String)>[];
  final bodies = <Map>[];
  late final tools = ToolRegistry([
    CreateReminderTool(ReminderStore(), ReminderScheduler(FakeReminderBackend())),
    ListRoomsTool(
      () => [
        const RoomEntry('!r:x', 'Family'),
        const RoomEntry('!d:x', 'Bob', isDirect: true),
        for (var i = 0; i < 60; i++) RoomEntry('!n$i:x', 'Noise $i'),
      ],
    ),
    SendMessageToContactTool(
      roomName: (id) => id == '!r:x' ? 'Family' : null,
      sender: (id, text) async => sent.add((id, text)),
    ),
  ]);
  AgentClient client(List<http.Response> script) {
    var i = 0;
    return AgentClient(
      fakeCore(MockClient((r) async {
        bodies.add(jsonDecode(r.body) as Map);
        return script[i < script.length ? i++ : script.length - 1];
      })),
    );
  }
}

const _send = {'room_id': '!r:x', 'text': 'running late'};
const _hist = [AgentMessage('user', 'go')];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('tool loop runs a local tool and returns the final text', () async {
    final e = _Env();
    final seen = <String>[];
    final out = await e
        .client([
          _toolUse('t1', 'create_reminder', {
            'title': 'milk',
            'time': '2099-12-02T09:00:00Z',
          }),
          _text('done'),
        ])
        .run('k', _hist, tools: e.tools, onToolResult: (s) => seen.add(s.toolName!));
    expect(out, 'done');
    expect(seen, ['create_reminder']);
    expect((await ReminderStore().load()).single.title, 'milk');
    // second request carries the tool result for the same id
    final last = (e.bodies[1]['messages'] as List).last as Map;
    expect((last['content'] as List).single['tool_use_id'], 't1');
    expect(e.bodies[0]['tools'], isNotEmpty);
  });

  test('list_rooms returns id, name, is_direct and the unread count without confirm; no message of a room that is not open', () async {
    final e = _Env();
    final out = jsonDecode(
      await e.tools.byName('list_rooms')!.run({'query': 'fam'}),
    ) as List;
    expect(out, [
      {'id': '!r:x', 'name': 'Family', 'is_direct': false, 'unread': 0, 'readable': false},
    ]);
    expect(e.tools.byName('list_rooms')!.outward, isFalse);
    final bob = jsonDecode(
      await e.tools.byName('list_rooms')!.run({'query': 'BOB'}),
    ) as List;
    expect((bob.single as Map)['is_direct'], true);
    // through the loop with no confirm callback
    final r = await e
        .client([_toolUse('t', 'list_rooms', {}), _text('ok')])
        .run('k', _hist, tools: e.tools);
    expect(r, 'ok');
    final last = (e.bodies[1]['messages'] as List).last as Map;
    expect(jsonEncode(last), isNot(contains('declined')));
    expect(jsonEncode(last), contains('Family'));
  });

  test('list_rooms says so when there are no rooms, not just []', () async {
    final out = await ListRoomsTool(() => const []).run({});
    expect(out, contains('No joined rooms'));
    expect(() => jsonDecode(out), throwsFormatException, reason: 'prose, not an empty list the model reads as "no chats"');
  });

  test('list_rooms with a filter that matches nothing is still the empty list', () async {
    final out = await ListRoomsTool(() => const [RoomEntry('!r:x', 'Family')]).run({'query': 'zzz'});
    expect(jsonDecode(out), isEmpty);
  });

  test('list_rooms fails loudly when the chat list cannot be read', () async {
    final tool = ListRoomsTool(() => throw StateError('backend not ready'));
    await expectLater(tool.run({}), throwsA(isA<ToolError>()));
    // through the loop the model hears an error, not an empty list
    final e = _Env();
    final loop = await e
        .client([_toolUse('t', 'list_rooms', {}), _text('ok')])
        .run('k', _hist, tools: ToolRegistry([tool]));
    expect(loop, 'ok');
    final last = (e.bodies[1]['messages'] as List).last as Map;
    expect(jsonEncode(last), contains('not available'));
    expect(jsonEncode(last), contains('is_error'));
  });

  test('list_rooms is capped at 50', () async {
    final e = _Env();
    final out = jsonDecode(await e.tools.byName('list_rooms')!.run({})) as List;
    expect(out.length, 50);
  });

  test('list_rooms then send still needs confirmation', () async {
    final e = _Env();
    var asked = 0;
    final out = await e
        .client([
          _toolUse('a', 'list_rooms', {'query': 'family'}),
          _toolUse('b', 'send_message_to_contact', _send),
          _text('fin'),
        ])
        .run(
          'k',
          _hist,
          tools: e.tools,
          confirm: (c) async {
            asked++;
            expect(e.sent, isEmpty);
            return true;
          },
        );
    expect(out, 'fin');
    expect(asked, 1);
    expect(e.sent, [('!r:x', 'running late')]);
  });

  test('loop cap surfaces toolLoopCap', () async {
    final e = _Env();
    final c = e.client([
      _toolUse('t', 'create_reminder', {'title': 'a', 'time': '2026-12-02'}),
    ]);
    await expectLater(
      c.run('k', _hist, tools: e.tools),
      throwsA(
        isA<AgentException>().having(
          (x) => x.kind,
          'kind',
          AgentErrorKind.toolLoopCap,
        ),
      ),
    );
    expect(e.bodies.length, AgentClient.maxToolRounds + 1);
  });

  test('outward tool waits for confirmation, nothing sent before it', () async {
    final e = _Env();
    final gate = Future<bool>.delayed(const Duration(milliseconds: 50), () {
      expect(e.sent, isEmpty);
      return true;
    });
    ToolConfirmation? shown;
    final out = await e
        .client([_toolUse('t', 'send_message_to_contact', _send), _text('ok')])
        .run(
          'k',
          _hist,
          tools: e.tools,
          confirm: (c) {
            shown = c;
            expect(e.sent, isEmpty);
            return gate;
          },
        );
    expect(out, 'ok');
    expect(shown!.room, 'Family');
    expect(shown!.text, 'running late');
    expect(e.sent, [('!r:x', 'running late')]);
  });

  test('decline returns declined by user and sends nothing', () async {
    final e = _Env();
    final out = await e
        .client([_toolUse('t', 'send_message_to_contact', _send), _text('ok')])
        .run('k', _hist, tools: e.tools, confirm: (_) async => false);
    expect(out, 'ok');
    expect(e.sent, isEmpty);
    final last = (e.bodies[1]['messages'] as List).last as Map;
    expect((last['content'] as List).single['content'], 'declined by user');
  });

  test('no confirm handler means outward tool is declined', () async {
    final e = _Env();
    await e
        .client([_toolUse('t', 'send_message_to_contact', _send), _text('ok')])
        .run('k', _hist, tools: e.tools);
    expect(e.sent, isEmpty);
  });

  test('unknown room is an error result, nothing sent', () async {
    final e = _Env();
    var asked = false;
    await e
        .client([
          _toolUse('t', 'send_message_to_contact', {
            'room_id': '!nope',
            'text': 'hi',
          }),
          _text('ok'),
        ])
        .run('k', _hist, tools: e.tools, confirm: (_) async => asked = true);
    expect(asked, isFalse);
    expect(e.sent, isEmpty);
  });

  testWidgets('confirm card shows room and text; confirm sends exactly it', (
    t,
  ) async {
    final e = _Env();
    final sec = _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake';
    final client = e.client([
      _toolUse('t', 'send_message_to_contact', _send),
      _text('all sent'),
    ]);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: AgentChatView(
          client: client,
          store: AgentStore(secure: sec),
          tools: e.tools,
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'tell them');
    await t.pump(); // Send follows the field: it is enabled by the frame after typing
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.byKey(AgentChatKeys.agentConfirmCard), findsOneWidget);
    expect(find.textContaining('Family'), findsOneWidget);
    expect(find.text('running late'), findsOneWidget);
    expect(e.sent, isEmpty);
    await t.tap(find.byKey(AgentChatKeys.agentConfirmSend));
    await t.pumpAndSettle();
    expect(e.sent, [('!r:x', 'running late')]);
    expect(find.byKey(AgentChatKeys.agentConfirmCard), findsNothing);
    expect(find.byKey(AgentChatKeys.agentToolRow(0)), findsOneWidget);
    expect(find.text('all sent'), findsOneWidget);
  });

  testWidgets('decline on the card sends nothing', (t) async {
    final e = _Env();
    final sec = _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake';
    final client = e.client([
      _toolUse('t', 'send_message_to_contact', _send),
      _text('ok then'),
    ]);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: AgentChatView(
          client: client,
          store: AgentStore(secure: sec),
          tools: e.tools,
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'tell them');
    await t.pump(); // Send follows the field: it is enabled by the frame after typing
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    await t.pump(const Duration(milliseconds: 100));
    await t.tap(find.byKey(AgentChatKeys.agentConfirmDecline));
    await t.pumpAndSettle();
    expect(e.sent, isEmpty);
    expect(find.textContaining('declined by user'), findsOneWidget);
  });
}
