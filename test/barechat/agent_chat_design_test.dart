// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Design 0.9 agent chat: tool calls render as step rows, the hub controls are
// reachable by their semantics identifiers, and the screen sends no orphan
// semantics nodes.
import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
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
import 'support/semantics_update_spy.dart';
import 'agent_fake_core.dart';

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

class _FakeTool extends AgentTool {
  _FakeTool(this.name, {this.reply = '{}'});
  @override
  final String name;
  final String reply;
  final calls = <Map<String, dynamic>>[];
  @override
  String get description => '';
  @override
  Map<String, dynamic> get inputSchema => const {};
  @override
  Future<String> run(Map<String, dynamic> args) async {
    calls.add(args);
    return reply;
  }
}

const _full = 'line one\nline two of the tool result';

Future<void> _open(WidgetTester t, {required bool hub}) async {
  final store = AgentStore(secure: _MemSecure());
  await store.saveConversation(AgentStore.newId(), AgentStore.newId(), [
    AgentMessage('user', 'check it'),
    AgentMessage('tool', _full, toolName: 'git_diff'),
    AgentMessage('assistant', 'Found a race'),
  ]);
  final tools = hub
      ? <AgentTool>[
          _FakeTool('hub_task_add', reply: '{"ok":true,"id":"task-1"}'),
          _FakeTool('hub_task_list'),
          _FakeTool('hub_whatsnew'),
          _FakeTool('hub_presence'),
        ]
      : <AgentTool>[];
  await t.pumpWidget(MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: AgentChatView(
      client: AgentClient(fakeCore(MockClient((_) async => http.Response('{}', 200)))),
      store: store,
      conversationId: (await store.loadConversations()).firstOrNull?.id,
      extraTools: () async => tools,
    ),
  ));
  await t.pumpAndSettle();
}

void main() {
  final spy = SpyTestBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final core = HubCore.instance;
    HubCore.instance = FakeHub().core();
    addTearDown(() => HubCore.instance = core);
    spy.model.violations.clear();
  });

  testWidgets('(a) tool message is a step row with the tool name; tap expands the full text', (t) async {
    await _open(t, hub: false);
    final row = find.byKey(AgentChatKeys.agentToolRow(0));
    expect(row, findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('git_diff')), findsOneWidget);
    // Collapsed: one line, newline folded; the full text is not shown.
    expect(find.text(_full), findsNothing);
    expect(find.textContaining('line one line two'), findsOneWidget);
    await t.tap(row);
    await t.pumpAndSettle();
    expect(find.text(_full), findsOneWidget);
    // The header collapses it again (the body is selectable text).
    await t.tap(find.text('git_diff'));
    await t.pumpAndSettle();
    expect(find.text(_full), findsNothing);
  });

  testWidgets('(b) hub task button and hub icon are found by semantics identifier and tappable', (t) async {
    final h = t.ensureSemantics();
    await _open(t, hub: true);
    final task = find.bySemanticsIdentifier(AgentChatIds.agentHubTask);
    expect(task, findsOneWidget);
    await t.tap(task);
    await t.pumpAndSettle();
    expect(find.textContaining('task-1'), findsOneWidget);
    final icon = find.bySemanticsIdentifier(AgentChatIds.agentHubOverview);
    expect(icon, findsOneWidget);
    await t.tap(icon);
    await t.pumpAndSettle();
    expect(find.byType(HubOverviewPage), findsOneWidget);
    h.dispose();
  });

  testWidgets('(c) agent chat with tool row and hub controls sends no orphan semantics nodes', (t) async {
    final h = t.ensureSemantics();
    await _open(t, hub: true);
    await t.tap(find.byKey(AgentChatKeys.agentToolRow(0)));
    await t.pumpAndSettle();
    await t.tap(find.byKey(AgentChatKeys.agentHubOverview));
    await t.pumpAndSettle();
    expect(spy.recorded, isNotEmpty);
    expect(spy.model.violations, isEmpty, reason: spy.model.violations.join('\n'));
    h.dispose();
  });
}
