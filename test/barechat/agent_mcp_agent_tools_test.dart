import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/mcp/mcp_agent_tools.dart';
import 'package:barechat/barechat/agent/mcp/mcp_client.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../mocks/mock_matrix_backend.dart';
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

/// Fake hubd: announces five tools, records every tools/call. A call to a
/// tool named in [failing] answers with isError.
class _Hubd implements McpTransport {
  final _out = StreamController<String>();
  final List<Map<String, dynamic>> calls = [];
  final Set<String> failing;
  _Hubd({this.failing = const {}});

  @override
  Stream<String> get lines => _out.stream;

  Map<String, dynamic> _tool(String n, [Map<String, dynamic>? ann]) => {
    'name': n,
    'description': 'desc $n',
    'inputSchema': {'type': 'object'},
    'annotations': ?ann,
  };

  @override
  void send(String line) {
    final m = jsonDecode(line) as Map<String, dynamic>;
    if (m['id'] == null) return;
    Object result;
    switch (m['method']) {
      case 'initialize':
        result = {
          'protocolVersion': '2025-06-18',
          'capabilities': {'tools': <String, dynamic>{}},
          'serverInfo': {'name': 'hubd', 'version': '0'},
        };
      case 'tools/list':
        result = {
          'tools': [
            _tool('hub_task_list'),
            _tool('hub_task_add'),
            _tool('hub_card_set'),
            _tool('hub_queue_wait'),
            _tool('odd_reader', {'readOnlyHint': true}),
          ],
        };
      case 'tools/call':
        final p = Map<String, dynamic>.from(m['params'] as Map);
        calls.add(p);
        result = {
          'isError': failing.contains(p['name']),
          'content': [
            {'type': 'text', 'text': 'ran ${p['name']}'},
          ],
        };
      default:
        result = {};
    }
    scheduleMicrotask(
      () => _out.add(jsonEncode({'jsonrpc': '2.0', 'id': m['id'], 'result': result})),
    );
  }

  @override
  Future<void> close() async {
    if (!_out.isClosed) await _out.close();
  }
}

/// A server policy: what runs without asking and what asks first.
const _policy = McpToolPolicy(
  readOnly: {'hub_task_list', 'odd_reader'},
  confirmed: {'hub_task_add'},
);

Future<List<AgentTool>> _expose(_Hubd t) async {
  final c = McpClient(t);
  await c.initialize();
  return mcpAgentTools(c, _policy);
}

http.Response _toolUse(String name, Map<String, dynamic> input) => http.Response(
  jsonEncode({
    'content': [
      {'type': 'tool_use', 'id': 'tu1', 'name': name, 'input': input},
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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('only allowed tools are exposed to the model', () async {
    final tools = await _expose(_Hubd());
    expect(
      tools.map((t) => t.name).toList()..sort(),
      ['hub_task_add', 'hub_task_list', 'odd_reader'],
    );
    expect(tools.firstWhere((t) => t.name == 'hub_task_add').outward, isTrue);
    expect(tools.firstWhere((t) => t.name == 'hub_task_list').outward, isFalse);
    expect(tools.firstWhere((t) => t.name == 'odd_reader').outward, isFalse);
  });

  test('read tool runs without confirmation; error result is a ToolError', () async {
    final t = _Hubd(failing: {'hub_task_list'});
    final tools = ToolRegistry(await _expose(t));
    await expectLater(
      tools.byName('hub_task_list')!.run({'project': 'p'}),
      throwsA(isA<ToolError>()),
    );
    expect(t.calls.single['name'], 'hub_task_list');

    final ok = _Hubd();
    final reg = ToolRegistry(await _expose(ok));
    expect(await reg.byName('odd_reader')!.run({}), 'ran odd_reader');
    expect(ok.calls.length, 1);
  });

  test('error reaches the model as is_error through the tool loop', () async {
    final t = _Hubd(failing: {'hub_task_list'});
    final reg = ToolRegistry(await _expose(t));
    final bodies = <Map<String, dynamic>>[];
    final client = AgentClient(
      fakeCore(MockClient((r) async {
        bodies.add(jsonDecode(r.body) as Map<String, dynamic>);
        return bodies.length == 1 ? _toolUse('hub_task_list', {}) : _text('done');
      })),
    );
    await client.run('k', const [AgentMessage('user', 'x')], tools: reg);
    final last = (bodies.last['messages'] as List).last as Map;
    final res = (last['content'] as List).single as Map;
    expect(res['is_error'], true);
    expect(res['content'], 'ran hub_task_list');
  });

  Future<(_Hubd, bool?)> driveAdd(bool accept) async {
    final t = _Hubd();
    final reg = ToolRegistry(await _expose(t));
    var n = 0;
    final client = AgentClient(
      fakeCore(MockClient((r) async => ++n == 1
          ? _toolUse('hub_task_add', {'project': 'p', 'text': 'do it'})
          : _text('ok'))),
    );
    ToolConfirmation? shown;
    await client.run(
      'k',
      const [AgentMessage('user', 'x')],
      tools: reg,
      confirm: (c) async {
        shown = c;
        return accept;
      },
    );
    expect(shown!.toolName, 'hub_task_add');
    expect(shown!.room, 'hubd: hub_task_add');
    expect(jsonDecode(shown!.text), {'project': 'p', 'text': 'do it'});
    return (t, accept);
  }

  test('declined outward call sends no tools/call', () async {
    final (t, _) = await driveAdd(false);
    expect(t.calls, isEmpty);
  });

  test('accepted outward call sends exactly one tools/call with the arguments', () async {
    final (t, _) = await driveAdd(true);
    expect(t.calls.length, 1);
    expect(t.calls.single['name'], 'hub_task_add');
    expect(t.calls.single['arguments'], {'project': 'p', 'text': 'do it'});
  });

  group('AgentChatView extraTools', () {
    // The built-in set these tests name is the one of a signed-in user: the
    // search and the send into a chat need an account (the set of a user
    // without one is in agent_signed_out_test.dart).
    setUp(() {
      BareChatBackend.injectTestBackend(MockMatrixBackend()..fakeLogin('anna', 'https://x.org'));
    });
    tearDown(BareChatBackend.resetBackend);

    Widget app(Widget home) => MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: home,
    );

    Future<List<Map<String, dynamic>>> send(
      WidgetTester t,
      Future<List<AgentTool>> Function() extra,
    ) async {
      final store = AgentStore(secure: _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake');
      final bodies = <Map<String, dynamic>>[];
      final client = AgentClient(
        fakeCore(MockClient((r) async {
          bodies.add(jsonDecode(r.body) as Map<String, dynamic>);
          return _text('fine');
        })),
      );
      await t.pumpWidget(app(AgentChatView(client: client, store: store, extraTools: extra)));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
      await t.pump(); // Send follows the field: it is enabled by the frame after typing
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pumpAndSettle();
      expect(find.text('fine'), findsOneWidget);
      return bodies;
    }

    testWidgets('the model sees the extra tool next to the built-in ones', (t) async {
      final fake = await _expose(_Hubd());
      final bodies = await send(t, () async => fake);
      final names = [for (final x in bodies.single['tools'] as List) (x as Map)['name']];
      expect(names, containsAll(['create_reminder', 'list_rooms', 'send_message_to_contact', 'hub_task_list', 'hub_task_add']));
      expect(names, isNot(contains('hub_card_set')));
    });

    testWidgets('failing extra tools do not stop sending', (t) async {
      final bodies = await send(t, () async => throw StateError('boom'));
      final names = [for (final x in bodies.single['tools'] as List) (x as Map)['name']];
      expect(names, [
        'cancel_reminder',
        'create_reminder',
        'current_time',
        'list_reminders',
        'list_rooms',
        'read_room',
        'search_messages',
        'send_message_to_contact',
      ], reason: 'the built-in tools, by name');
    });

    testWidgets('hanging extra tools time out and sending still works', (t) async {
      final never = Completer<List<AgentTool>>();
      final store = AgentStore(secure: _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake');
      final client = AgentClient(fakeCore(MockClient((r) async => _text('fine'))));
      await t.pumpWidget(app(AgentChatView(client: client, store: store, extraTools: () => never.future)));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
      await t.pump(); // Send follows the field: it is enabled by the frame after typing
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      expect(find.text('fine'), findsOneWidget);
    });
  });
}
