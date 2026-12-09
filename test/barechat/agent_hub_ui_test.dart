import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

/// Fake hub tool: records calls, answers with [reply] or throws [error].
class _FakeTool extends AgentTool {
  _FakeTool(this.name, {this.reply = '{}', this.error});
  @override
  final String name;
  final String reply;
  final Object? error;
  final calls = <Map<String, dynamic>>[];
  @override
  String get description => '';
  @override
  Map<String, dynamic> get inputSchema => const {};
  @override
  Future<String> run(Map<String, dynamic> args) async {
    calls.add(args);
    if (error != null) throw error!;
    return reply;
  }
}

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: home,
);

Future<AgentStore> _storeWithAssistant() async {
  final store = AgentStore(secure: _MemSecure());
  await store.saveConversation(AgentStore.newId(), AgentStore.newId(), [AgentMessage('user', 'hi'), AgentMessage('assistant', 'Do the thing')]);
  return store;
}

Future<void> _open(WidgetTester t, AgentStore store, List<AgentTool> hub, {bool hubView = false}) async {
  await t.pumpWidget(_app(AgentChatView(
    client: AgentClient(fakeCore(MockClient((_) async => http.Response('{}', 200)))),
    store: store,
    conversationId: (await store.loadConversations()).firstOrNull?.id,
    extraTools: () async => hub,
    hubViewEnabled: hubView,
  )));
  await t.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('(a) task button calls hub_task_add once with the message and shows id', (t) async {
    final add = _FakeTool('hub_task_add', reply: '{"ok":true,"id":"***REMOVED***"}');
    await _open(t, await _storeWithAssistant(), [add]);
    expect(find.byKey(const ValueKey('agent_hub_task')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('agent_hub_task')));
    await t.pumpAndSettle();
    expect(add.calls.length, 1);
    expect(add.calls.single['text'], 'Do the thing');
    expect(find.textContaining('***REMOVED***'), findsOneWidget);
  });

  testWidgets('(a) task error is shown in the snackbar', (t) async {
    final add = _FakeTool('hub_task_add', error: const ToolError('hub down'));
    await _open(t, await _storeWithAssistant(), [add]);
    await t.tap(find.byKey(const ValueKey('agent_hub_task')));
    await t.pumpAndSettle();
    expect(find.textContaining('hub down'), findsOneWidget);
  });

  testWidgets('(b) without hubd neither the action nor the hub icon exist', (t) async {
    await _open(t, await _storeWithAssistant(), const []);
    expect(find.text('Do the thing'), findsOneWidget);
    expect(find.byKey(const ValueKey('agent_hub_task')), findsNothing);
    expect(find.byKey(const ValueKey('agent_hub_overview')), findsNothing);
  });

  testWidgets('(b) with hubd the icon opens the overview page', (t) async {
    final tools = [
      _FakeTool('hub_task_add'),
      _FakeTool('hub_task_list', reply: '{"tasks":[{"id":"7","text":"Open one"}]}'),
      _FakeTool('hub_whatsnew', reply: '{}'),
      _FakeTool('hub_presence', reply: '{}'),
    ];
    await _open(t, await _storeWithAssistant(), tools, hubView: true);
    await t.tap(find.byKey(const ValueKey('agent_hub_overview')));
    await t.pumpAndSettle();
    expect(find.text('Open one'), findsOneWidget);
  });

  testWidgets('(c) overview shows tasks, journal and presence', (t) async {
    final tools = [
      _FakeTool('hub_task_list', reply: '{"tasks":[{"id":"7","text":"Open one","project":"p"}],"total":1}'),
      _FakeTool('hub_whatsnew', reply: '{"entries":[{"ts":"2026-12-05","agent":"orch","kind":"note","text":"Journal line"}]}'),
      _FakeTool('hub_presence', reply: '{"agents":[{"agent":"coder-7","role":"coder"}]}'),
    ];
    await t.pumpWidget(_app(HubOverviewPage(tools: tools)));
    await t.pumpAndSettle();
    expect(find.text('Open one'), findsOneWidget);
    await t.tap(find.text('Journal'));
    await t.pumpAndSettle();
    expect(find.text('Journal line'), findsOneWidget);
    await t.tap(find.text('Presence'));
    await t.pumpAndSettle();
    expect(find.text('coder-7'), findsOneWidget);
    expect(tools[0].calls.single, {'status': 'open'});
  });

  testWidgets('(c) overview shows the error text when the tool throws; missing tool degrades', (t) async {
    final tools = [_FakeTool('hub_task_list', error: const ToolError('boom'))];
    await t.pumpWidget(_app(HubOverviewPage(tools: tools)));
    await t.pumpAndSettle();
    expect(find.textContaining('boom'), findsOneWidget);
    await t.tap(find.text('Journal'));
    await t.pumpAndSettle();
    expect(find.text('This hub tool is not available.'), findsOneWidget);
  });
}
