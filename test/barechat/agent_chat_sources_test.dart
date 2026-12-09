// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The user's conversations with the agent as the agent's own tools read them:
// listed with the current one marked, named by their title, read page by page
// without the tool steps and the errors, and never behind a question. (The
// Matrix side of AgentChatSources needs the native backend and is not here.)
import 'dart:convert';

import 'package:barechat/barechat/agent/agent_chat_sources.dart';
import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/domain/room_access.dart';
import 'package:barechat/barechat/agent/domain/room_tools.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{};
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => m[key];
}

Future<void> _tick() => Future<void>.delayed(const Duration(milliseconds: 3));

void main() {
  late AgentStore store;
  late String a;
  late String b;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = AgentStore(secure: _MemSecure());
    a = AgentStore.newId();
    b = AgentStore.newId();
    await store.saveConversation(a, AgentStore.newId(), [
      const AgentMessage('user', 'groceries'),
      const AgentMessage('tool', 'step', toolName: 'list_rooms'),
      const AgentMessage('assistant', 'milk and bread'),
      const AgentMessage('assistant', 'boom', isError: true),
    ]);
    await _tick();
    await store.saveConversation(b, AgentStore.newId(), [
      const AgentMessage('user', 'trip to Rome'),
      const AgentMessage('assistant', 'three days'),
    ]);
  });

  AgentChatSources sources(String current) => AgentChatSources(store: store, currentConversation: current);

  test('the list has a row per conversation, the current one marked, with its preview', () async {
    final rows = await sources(b).agentChats();
    expect(rows.map((r) => r.name).toSet(), {'groceries', 'trip to Rome'});
    final cur = rows.singleWhere((r) => r.isCurrent);
    expect(cur.id, AgentRoomAccess.agentChatId(b));
    expect(cur.isAgentChat, isTrue);
    expect(cur.lastText, 'three days');
    expect(cur.activity, greaterThan(0));
  });

  test('a conversation is named by its title; an unknown one has no name', () async {
    expect(await sources(a).roomName(AgentRoomAccess.agentChatId(a)), 'groceries');
    expect(await sources(a).roomName(AgentRoomAccess.agentChatId('nope')), isNull);
  });

  test('a page: what was said, not the tool steps nor the errors; the user is "me"', () async {
    final page = await sources(b).readPage(AgentRoomAccess.agentChatId(a), limit: 30);
    expect([for (final l in page.lines) (l.sender, l.text)], [
      (agentChatUser, 'groceries'),
      (agentChatAgent, 'milk and bread'),
    ]);
    expect(page.older, isNull, reason: 'that is the whole conversation');
  });

  test('older pages: the token goes back, page by page, to the start', () async {
    final id = AgentStore.newId();
    await store.saveConversation(id, AgentStore.newId(), [
      for (var i = 0; i < 7; i++) AgentMessage(i.isEven ? 'user' : 'assistant', 'line $i'),
    ]);
    final s = sources(b);
    final chat = AgentRoomAccess.agentChatId(id);
    final p1 = await s.readPage(chat, limit: 3);
    expect(p1.lines.map((l) => l.text), ['line 4', 'line 5', 'line 6']);
    expect(p1.older, '4');
    final p2 = await s.readPage(chat, before: p1.older, limit: 3);
    expect(p2.lines.map((l) => l.text), ['line 1', 'line 2', 'line 3']);
    final p3 = await s.readPage(chat, before: p2.older, limit: 3);
    expect(p3.lines.map((l) => l.text), ['line 0']);
    expect(p3.older, isNull);
    final junk = await s.readPage(chat, before: 'junk', limit: 2);
    expect(junk.lines.map((l) => l.text), ['line 5', 'line 6'], reason: 'a token that is not ours starts from the newest');
  });

  test('through the tools: list_rooms shows the conversations and read_room reads one without a question', () async {
    final s = sources(b);
    final access = AgentRoomAccess();
    final list = ListRoomsTool(() => const [], agentChats: s.agentChats, access: access);
    final read = ReadRoomTool(read: s.readPage, roomName: s.roomName, access: access);
    final rows = jsonDecode(await list.run({})) as List;
    expect(rows.length, 2);
    expect(rows.first['is_current'], isTrue, reason: 'b was saved last');
    expect(rows.first['readable'], isTrue);
    expect(rows.first['last_message']['text'], 'three days');
    final chat = AgentRoomAccess.agentChatId(a);
    expect(await read.consent({'room_id': chat}), isNull);
    final out = jsonDecode(await read.run({'room_id': chat})) as Map;
    expect(out['room'], 'groceries');
    expect((out['messages'] as List).map((m) => m['text']), ['groceries', 'milk and bread']);
  });
}
