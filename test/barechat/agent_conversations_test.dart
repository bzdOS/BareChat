// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The agent keeps any number of conversations: each is a row in the chat list
// with its own messages, session and model choice. The single conversation of
// the earlier versions moves into the index; a stored value that cannot be
// read is kept aside, never written over.
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_list_entry.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentChatKeys, AgentListEntryKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_fake_core.dart';
import 'support/memory_records.dart';

/// A store whose first selection read waits for `gate`: the gap after a cold start.
class _GatedStore extends AgentStore {
  final Future<void> gate;
  _GatedStore(this.gate, {super.secure});
  @override
  Future<AgentSelection> loadSelection() async {
    await gate;
    return super.loadSelection();
  }
}

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{};
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => m[key];
  @override
  Future<void> write({required String key, required String? value, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    m[key] = value!;
  }
  @override
  Future<void> delete({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    m.remove(key);
  }
}

Map<String, String> _aside() =>
    (DeviceRecords.instance as MemoryRecords).data[DeviceRecords.unreadableKind] ?? const {};

Map<String, Object> _row(String id, String title) =>
    {'id': id, 'session': id, 'title': title, 'preview': '', 'updatedAt': 1};

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: home,
);

const _u = AgentMessage('user', 'hi');
const _a = AgentMessage('assistant', 'hello');

Future<void> _tick() => Future<void>.delayed(const Duration(milliseconds: 3));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  AgentStore newStore() => AgentStore(secure: _MemSecure());

  group('store', () {
    test('a saved conversation is a row: titled by the first thing said, previewed by the last', () async {
      final s = newStore();
      final id = AgentStore.newId();
      final session = AgentStore.newId();
      await s.saveConversation(id, session, [
        const AgentMessage('user', '  plan   my\nweek  '),
        const AgentMessage('tool', 'step output', toolName: 'list_rooms'),
        const AgentMessage('assistant', 'Here is the plan'),
        const AgentMessage('assistant', 'boom', isError: true),
      ]);
      final c = (await s.loadConversations()).single;
      expect(c.id, id);
      expect(c.session, session);
      expect(c.title, 'plan my week');
      expect(c.preview, 'Here is the plan', reason: 'not the tool step, not the error');
      expect((await s.loadConversationHistory(id)).length, 4);
    });

    test('the title stays the first thing said when the conversation goes on', () async {
      final s = newStore();
      final id = AgentStore.newId();
      final session = AgentStore.newId();
      await s.saveConversation(id, session, [_u, _a]);
      await s.saveConversation(id, session, [_u, _a, const AgentMessage('user', 'and then'), const AgentMessage('assistant', 'ok')]);
      final c = (await s.loadConversations()).single;
      expect(c.title, 'hi');
      expect(c.preview, 'ok');
    });

    test('long titles and previews are cut to one line', () async {
      final t = AgentConversation.titleOf([AgentMessage('user', 'x' * 100)]);
      expect(t.length, 40);
      expect(t.endsWith('…'), isTrue);
      final p = AgentConversation.previewOf([AgentMessage('assistant', 'y\n' * 100)]);
      expect(p.contains('\n'), isFalse);
      expect(p.length, lessThanOrEqualTo(80));
    });

    test('most recently active first', () async {
      final s = newStore();
      final a = AgentStore.newId();
      final b = AgentStore.newId();
      await s.saveConversation(a, AgentStore.newId(), [_u, _a]);
      await _tick();
      await s.saveConversation(b, AgentStore.newId(), [_u, _a]);
      expect((await s.loadConversations()).map((c) => c.id), [b, a]);
      await _tick();
      await s.saveConversation(a, (await s.conversation(a))!.session, [_u, _a, _u, _a]);
      expect((await s.loadConversations()).map((c) => c.id), [a, b]);
    });

    test('an empty history is no conversation: Clear removes the row, never keeps a blank one', () async {
      final s = newStore();
      final id = AgentStore.newId();
      final session = AgentStore.newId();
      await s.saveConversation(id, session, [_u, _a]);
      await s.saveChatSelection(session, AgentProvider.zai, 'glm-4.6', null);
      await s.saveConversation(id, AgentStore.newId(), const []);
      expect(await s.loadConversations(), isEmpty);
      expect(await s.loadConversationHistory(id), isEmpty);
      expect((await s.loadChatSelection(session)).provider, isNull, reason: 'the choice of the gone session goes too');
      await s.saveConversation(AgentStore.newId(), AgentStore.newId(), const []);
      expect(await s.loadConversations(), isEmpty, reason: 'a new empty one is not created either');
    });

    test('delete removes the row, the messages and the model choice of that conversation only', () async {
      final s = newStore();
      final a = AgentStore.newId();
      final b = AgentStore.newId();
      final sa = AgentStore.newId();
      final sb = AgentStore.newId();
      await s.saveConversation(a, sa, [_u, _a]);
      await s.saveConversation(b, sb, [_u, _a]);
      await s.saveChatSelection(sa, AgentProvider.zai, 'glm-4.6', null);
      await s.saveChatSelection(sb, AgentProvider.openrouter, 'or-b', null);
      await s.deleteConversation(a);
      expect((await s.loadConversations()).map((c) => c.id), [b]);
      expect(await s.loadConversationHistory(a), isEmpty);
      expect((await s.loadChatSelection(sa)).provider, isNull);
      expect((await s.loadChatSelection(sb)).model, 'or-b');
      expect(await s.loadConversationHistory(b), hasLength(2));
      await s.deleteConversation('nope'); // unknown: nothing happens
    });

    test('Clear gives the conversation a new session and drops the old choice', () async {
      final s = newStore();
      final id = AgentStore.newId();
      final old = AgentStore.newId();
      await s.saveConversation(id, old, [_u, _a]);
      final fresh = AgentStore.newId();
      await s.saveConversation(id, fresh, [_u, _a, _u, _a]);
      expect((await s.conversation(id))!.session, fresh);
    });

    test('parallel saves of different conversations all land', () async {
      final s = newStore();
      final ids = [for (var i = 0; i < 6; i++) AgentStore.newId()];
      await Future.wait([for (final id in ids) s.saveConversation(id, AgentStore.newId(), [_u, _a])]);
      expect((await s.loadConversations()).map((c) => c.id).toSet(), ids.toSet());
    });

    test('rename: the name is kept as the conversation goes on; empty goes back to the first message', () async {
      final s = newStore();
      final id = AgentStore.newId();
      final session = AgentStore.newId();
      await s.saveConversation(id, session, [_u, _a]);
      expect(await s.renameConversation(id, '  Holiday\nplans  '), isTrue);
      expect((await s.conversation(id))!.title, 'Holiday plans');
      await s.saveConversation(id, session, [_u, _a, const AgentMessage('user', 'more'), const AgentMessage('assistant', 'ok')]);
      final c = (await s.conversation(id))!;
      expect(c.title, 'Holiday plans', reason: 'a later save does not take the name back');
      expect(c.preview, 'ok');
      expect(c.session, session);
      expect(await s.renameConversation(id, '   '), isTrue);
      expect((await s.conversation(id))!.title, 'hi');
    });

    test('rename: a long name is cut to what a row shows; an unknown conversation is false', () async {
      final s = newStore();
      final id = AgentStore.newId();
      await s.saveConversation(id, AgentStore.newId(), [_u, _a]);
      await s.renameConversation(id, 'x' * 100);
      final t = (await s.conversation(id))!.title;
      expect(t.length, AgentConversation.titleMax);
      expect(await s.renameConversation('nope', 'a'), isFalse);
      expect(await newStore().renameConversation('nope', 'a'), isFalse, reason: 'no index yet');
    });

    test('rename survives a restart, and Clear (a new conversation) takes it away with the old one', () async {
      final s = newStore();
      final id = AgentStore.newId();
      await s.saveConversation(id, AgentStore.newId(), [_u, _a]);
      await s.renameConversation(id, 'Holiday');
      expect((await newStore().conversation(id))!.title, 'Holiday');
      await s.saveConversation(id, AgentStore.newId(), const []);
      await s.saveConversation(id, AgentStore.newId(), [const AgentMessage('user', 'fresh'), _a]);
      expect((await s.conversation(id))!.title, 'fresh');
    });

    test('listeners hear about a save and a delete', () async {
      final s = newStore();
      var heard = 0;
      s.addListener(() => heard++);
      final id = AgentStore.newId();
      await s.saveConversation(id, AgentStore.newId(), [_u, _a]);
      expect(heard, 1);
      await s.deleteConversation(id);
      expect(heard, 2);
    });
  });

  group('the single conversation of the earlier versions', () {
    test('moves into the index with its messages and its session, the old keys go', () async {
      final session = AgentStore.newId();
      SharedPreferences.setMockInitialValues({
        'agent_history_v1': jsonEncode([_u.toJson(), _a.toJson()]),
        'agent_session_v1': session,
        'agent_selection_v1.$session': jsonEncode({'provider': 'zai', 'model': 'glm-4.6'}),
      });
      final s = newStore();
      final c = (await s.loadConversations()).single;
      expect(c.id, session);
      expect(c.session, session, reason: 'its model choice is keyed by the session and stays with it');
      expect(c.title, 'hi');
      expect(await s.loadConversationHistory(c.id), hasLength(2));
      final p = await SharedPreferences.getInstance();
      expect(p.containsKey('agent_history_v1'), isFalse);
      expect(p.containsKey('agent_session_v1'), isFalse);
      // again: the same, nothing doubled
      expect((await newStore().loadConversations()).single.id, session);
    });

    test('a session id without messages makes no conversation', () async {
      SharedPreferences.setMockInitialValues({'agent_session_v1': AgentStore.newId()});
      expect(await newStore().loadConversations(), isEmpty);
    });

    test('damaged messages are kept aside, not lost, and no conversation is made of them', () async {
      SharedPreferences.setMockInitialValues({'agent_history_v1': '{broken', 'agent_session_v1': AgentStore.newId()});
      expect(await newStore().loadConversations(), isEmpty);
      expect(_aside()['agent_history_v1'], '{broken');
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    });

    test('leftovers of the old keys next to an index are dropped', () async {
      SharedPreferences.setMockInitialValues({
        'agent_chats_v1': jsonEncode([_row('a', 'kept')]),
        'agent_history_v1.a': jsonEncode([_u.toJson(), _a.toJson()]),
        'agent_history_v1': '[]',
        'agent_session_v1': 'x',
      });
      expect((await newStore().loadConversations()).map((c) => c.id), ['a']);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    });
  });

  group('damaged data', () {
    test('a damaged index is kept aside and rebuilt from the messages that are there', () async {
      SharedPreferences.setMockInitialValues({
        'agent_chats_v1': 'not json',
        'agent_history_v1.a': jsonEncode([const AgentMessage('user', 'first chat').toJson(), _a.toJson()]),
        'agent_history_v1.b': jsonEncode([const AgentMessage('user', 'second chat').toJson(), _a.toJson()]),
      });
      final rebuilt = await newStore().loadConversations();
      expect(rebuilt.map((c) => c.id).toSet(), {'a', 'b'});
      expect({for (final c in rebuilt) c.title}, {'first chat', 'second chat'});
      expect(_aside()['agent_chats_v1'], 'not json');
    });

    test('one bad entry of the index costs only that entry', () async {
      final raw = jsonEncode([_row('a', 'kept'), {'nonsense': true}]);
      SharedPreferences.setMockInitialValues({
        'agent_chats_v1': raw,
        'agent_history_v1.a': jsonEncode([_u.toJson()]),
      });
      expect((await newStore().loadConversations()).map((c) => c.id), ['a']);
      expect(_aside()['agent_chats_v1'], raw);
    });

    test('one bad message costs only that message, the text is kept aside', () async {
      final raw = jsonEncode([_u.toJson(), _a.toJson(), 'garbage']);
      SharedPreferences.setMockInitialValues({'agent_history_v1.a': raw});
      expect(await newStore().loadConversationHistory('a'), hasLength(2));
      expect(_aside()['agent_history_v1.a'], raw);
    });

    test('a damaged record is kept aside before its place is written', () async {
      final s = newStore();
      await s.saveConversation('a', 'x', [_u, _a]);
      await DeviceRecords.instance.apply([RecordOp.put('agent_msg.a', '000001', 'garbage')]);
      expect(await s.loadConversationHistory('a'), hasLength(1));
      await s.saveConversation('a', 'x', [_u, const AgentMessage('assistant', 'again')]);
      expect(_aside()['agent_msg.a/000001'], 'garbage');
    });
  });

  group('chat list rows', () {
    Future<AgentStore> keyed() async => AgentStore(
      secure: _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake',
    );

    testWidgets('before the store has answered the row is empty, never the add-a-key row that opens settings', (t) async {
      final gate = Completer<void>();
      final store = _GatedStore(gate.future, secure: _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake');
      await store.saveConversation(AgentStore.newId(), AgentStore.newId(), [const AgentMessage('user', 'hi'), const AgentMessage('assistant', 'ok')]);
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pump(const Duration(milliseconds: 50));
      // the store is still answering: nothing tappable that opens the key page
      expect(find.byKey(AgentListEntryKeys.agentListEntrySetup), findsNothing);
      expect(find.text('AI agent'), findsNothing);
      gate.complete();
      await t.pumpAndSettle();
      expect(find.byKey(AgentListEntryKeys.agentListEntrySetup), findsNothing);
      expect(find.text('AI agent: hi'), findsOneWidget);
    });

    testWidgets('no conversation yet: one row that opens a new chat', (t) async {
      final store = await keyed();
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pumpAndSettle();
      expect(find.byKey(AgentListEntryKeys.agentListEntry), findsOneWidget);
      expect(find.byKey(AgentListEntryKeys.agentListNewChat), findsNothing);
      await t.tap(find.byKey(AgentListEntryKeys.agentListEntry));
      await t.pumpAndSettle();
      final view = t.widget<AgentChatView>(find.byType(AgentChatView));
      expect(view.conversationId, isNull);
    });

    testWidgets('one row per conversation, newest first, each with its title and preview, and a row for a new chat', (t) async {
      final store = await keyed();
      final a = AgentStore.newId();
      final b = AgentStore.newId();
      await store.saveConversation(a, AgentStore.newId(), [const AgentMessage('user', 'groceries'), const AgentMessage('assistant', 'milk and bread')]);
      await t.runAsync(_tick); // the store stamps real time
      await store.saveConversation(b, AgentStore.newId(), [const AgentMessage('user', 'trip to Rome'), const AgentMessage('assistant', 'three days')]);
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pumpAndSettle();
      expect(find.byKey(AgentListEntryKeys.agentListEntry), findsNothing);
      expect(find.byKey(AgentListEntryKeys.agentListChat(a)), findsOneWidget);
      expect(find.byKey(AgentListEntryKeys.agentListChat(b)), findsOneWidget);
      expect(find.text('AI agent: groceries'), findsOneWidget);
      expect(find.text('milk and bread'), findsOneWidget);
      expect(find.text('AI agent: trip to Rome'), findsOneWidget);
      expect(
        t.getTopLeft(find.byKey(AgentListEntryKeys.agentListChat(b))).dy,
        lessThan(t.getTopLeft(find.byKey(AgentListEntryKeys.agentListChat(a))).dy),
        reason: 'the newest on top',
      );
      expect(find.byKey(AgentListEntryKeys.agentListNewChat), findsOneWidget);
      expect(find.text('New chat'), findsOneWidget);
    });

    testWidgets('a row opens its own conversation; the new-chat row opens an empty one', (t) async {
      final store = await keyed();
      final a = AgentStore.newId();
      final b = AgentStore.newId();
      await store.saveConversation(a, AgentStore.newId(), [const AgentMessage('user', 'groceries'), const AgentMessage('assistant', 'milk and bread')]);
      await store.saveConversation(b, AgentStore.newId(), [const AgentMessage('user', 'trip to Rome'), const AgentMessage('assistant', 'three days')]);
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListChat(a)));
      await t.pumpAndSettle();
      expect(t.widget<AgentChatView>(find.byType(AgentChatView)).conversationId, a);
      expect(find.text('milk and bread'), findsOneWidget);
      expect(find.text('three days'), findsNothing, reason: 'the other conversation is not mixed in');
      await t.pageBack();
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListNewChat));
      await t.pumpAndSettle();
      expect(t.widget<AgentChatView>(find.byType(AgentChatView)).conversationId, isNull);
      expect(find.text('milk and bread'), findsNothing);
      expect(find.text('Message the agent'), findsOneWidget);
    });

    testWidgets('a long press offers delete, which asks; cancel keeps the chat, confirm deletes only that one', (t) async {
      final store = await keyed();
      final a = AgentStore.newId();
      final b = AgentStore.newId();
      await store.saveConversation(a, AgentStore.newId(), [const AgentMessage('user', 'groceries'), const AgentMessage('assistant', 'milk and bread')]);
      await t.runAsync(_tick); // the store stamps real time
      await store.saveConversation(b, AgentStore.newId(), [const AgentMessage('user', 'trip to Rome'), const AgentMessage('assistant', 'three days')]);
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pumpAndSettle();
      await t.longPress(find.byKey(AgentListEntryKeys.agentListChat(a)));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListDelete));
      await t.pumpAndSettle();
      expect(find.text('Delete this chat?'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.byKey(AgentListEntryKeys.agentListChat(a)), findsOneWidget);

      await t.longPress(find.byKey(AgentListEntryKeys.agentListChat(a)));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListDelete));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListDeleteConfirm));
      await t.pumpAndSettle();
      expect(find.byKey(AgentListEntryKeys.agentListChat(a)), findsNothing);
      expect(find.byKey(AgentListEntryKeys.agentListChat(b)), findsOneWidget);
      expect(await store.loadConversationHistory(a), isEmpty);
    });

    testWidgets('rename: the long-press menu, the dialog starts with the name, Save renames, the row shows it', (t) async {
      final store = await keyed();
      final a = AgentStore.newId();
      await store.saveConversation(a, AgentStore.newId(), [const AgentMessage('user', 'groceries'), const AgentMessage('assistant', 'milk')]);
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pumpAndSettle();
      await t.longPress(find.byKey(AgentListEntryKeys.agentListChat(a)));
      await t.pumpAndSettle();
      expect(find.text('Rename'), findsOneWidget);
      await t.tap(find.byKey(AgentListEntryKeys.agentListRename));
      await t.pumpAndSettle();
      expect(find.text('Rename this chat'), findsOneWidget);
      expect(t.widget<TextField>(find.byKey(AgentListEntryKeys.agentListRenameField)).controller!.text, 'groceries');
      await t.enterText(find.byKey(AgentListEntryKeys.agentListRenameField), 'Weekly shop');
      await t.tap(find.byKey(AgentListEntryKeys.agentListRenameConfirm));
      await t.pumpAndSettle();
      expect(find.text('AI agent: Weekly shop'), findsOneWidget);
      expect(find.text('AI agent: groceries'), findsNothing);
      expect(find.text('milk'), findsOneWidget, reason: 'the preview is the last answer, as before');
    });

    testWidgets('after a rename the row still opens its conversation', (t) async {
      final store = await keyed();
      final a = AgentStore.newId();
      await store.saveConversation(a, AgentStore.newId(), [const AgentMessage('user', 'groceries'), const AgentMessage('assistant', 'milk')]);
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pumpAndSettle();
      await t.longPress(find.byKey(AgentListEntryKeys.agentListChat(a)));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListRename));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentListEntryKeys.agentListRenameField), 'Weekly shop');
      await t.tap(find.byKey(AgentListEntryKeys.agentListRenameConfirm));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListChat(a)));
      await t.pumpAndSettle();
      expect(t.widget<AgentChatView>(find.byType(AgentChatView)).conversationId, a);
      expect(find.text('milk'), findsOneWidget);
    });

    testWidgets('rename: Cancel changes nothing', (t) async {
      final store = await keyed();
      final a = AgentStore.newId();
      await store.saveConversation(a, AgentStore.newId(), [_u, _a]);
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pumpAndSettle();
      await t.longPress(find.byKey(AgentListEntryKeys.agentListChat(a)));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListRename));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentListEntryKeys.agentListRenameField), 'other');
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.text('AI agent: hi'), findsOneWidget);
    });

    testWidgets('deleting the last one brings the single row back', (t) async {
      final store = await keyed();
      final a = AgentStore.newId();
      await store.saveConversation(a, AgentStore.newId(), [_u, _a]);
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pumpAndSettle();
      await t.longPress(find.byKey(AgentListEntryKeys.agentListChat(a)));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListDelete));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentListEntryKeys.agentListDeleteConfirm));
      await t.pumpAndSettle();
      expect(find.byKey(AgentListEntryKeys.agentListEntry), findsOneWidget);
      expect(find.byKey(AgentListEntryKeys.agentListNewChat), findsNothing);
    });
  });

  group('the chat', () {
    http.Response reply(String text) => http.Response(
      jsonEncode({
        'content': [
          {'type': 'text', 'text': text},
        ],
      }),
      200,
    );

    Future<AgentStore> open(WidgetTester t, {String? conversationId, AgentStore? store}) async {
      final s = store ?? AgentStore(secure: _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake');
      await t.pumpWidget(_app(AgentChatView(
        client: AgentClient(fakeCore(MockClient((r) async => reply('answer')))),
        store: s,
        conversationId: conversationId,
        tools: ToolRegistry([]),
      )));
      await t.pumpAndSettle();
      return s;
    }

    Future<void> say(WidgetTester t, String text) async {
      await t.enterText(find.byKey(AgentChatKeys.agentInput), text);
      await t.pump();
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pumpAndSettle();
    }

    testWidgets('a new chat is not in the list until its first message, then it is', (t) async {
      final s = await open(t);
      expect(await s.loadConversations(), isEmpty);
      await say(t, 'plan my week');
      final c = (await s.loadConversations()).single;
      expect(c.title, 'plan my week');
      expect(c.preview, 'answer');
      expect(await s.loadConversationHistory(c.id), hasLength(2));
    });

    testWidgets('two conversations keep their own messages', (t) async {
      final s = await open(t);
      await say(t, 'first topic');
      await t.pumpWidget(_app(const SizedBox()));
      await open(t, store: s); // a new chat next to it
      await say(t, 'second topic');
      final list = await s.loadConversations();
      expect(list.map((c) => c.title).toSet(), {'first topic', 'second topic'});
      for (final c in list) {
        final h = await s.loadConversationHistory(c.id);
        expect(h.where((m) => m.role == 'user').single.text, c.title);
      }
    });

    testWidgets('an existing conversation continues in its own row', (t) async {
      final s = await open(t);
      await say(t, 'hello');
      final id = (await s.loadConversations()).single.id;
      await t.pumpWidget(_app(const SizedBox()));
      await open(t, store: s, conversationId: id);
      expect(find.text('hello'), findsOneWidget);
      await say(t, 'and more');
      expect((await s.loadConversations()), hasLength(1), reason: 'the same row');
      expect(await s.loadConversationHistory(id), hasLength(4));
    });

    testWidgets('Clear starts the conversation over: same row id, a new session, no blank row in between', (t) async {
      final s = await open(t);
      await say(t, 'hello');
      final c = (await s.loadConversations()).single;
      await t.tap(find.byKey(AgentChatKeys.agentClear));
      await t.pumpAndSettle();
      expect(await s.loadConversations(), isEmpty, reason: 'Clear leaves no blank row');
      await say(t, 'fresh start');
      final again = (await s.loadConversations()).single;
      expect(again.id, c.id, reason: 'the same conversation id, started over');
      expect(again.session, isNot(c.session), reason: 'the provider gets a new session');
      expect(again.title, 'fresh start');
    });

    testWidgets('New chat in the app bar leaves this one in the list and opens an empty one', (t) async {
      final s = await open(t);
      expect(find.byKey(AgentChatKeys.agentNewChat), findsNothing, reason: 'a chat with nothing said is new already');
      await say(t, 'first topic');
      await t.tap(find.byKey(AgentChatKeys.agentNewChat));
      await t.pumpAndSettle();
      expect(find.text('first topic'), findsNothing);
      expect(find.text('Message the agent'), findsOneWidget);
      expect((await s.loadConversations()).map((c) => c.title), ['first topic']);
      await say(t, 'second topic');
      expect((await s.loadConversations()).map((c) => c.title).toSet(), {'first topic', 'second topic'});
    });
  });
}
