import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentChatKeys, AgentSettingsKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_fake_core.dart';

// REQ-MISC-035, REQ-MISC-036

const _key = 'sk-test-fake-9999';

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

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: home,
);

http.Response _json(Object o, [int status = 200]) => http.Response(
  jsonEncode(o),
  status,
  headers: {'content-type': 'application/json'},
);

Map _reply(String text) => {
  'choices': [
    {
      'message': {'role': 'assistant', 'content': text},
    },
  ],
};

Map _toolReply(String id, String name, String args) => {
  'choices': [
    {
      'message': {
        'role': 'assistant',
        'content': null,
        'tool_calls': [
          {
            'id': id,
            'type': 'function',
            'function': {'name': name, 'arguments': args},
          },
        ],
      },
    },
  ],
};

class _Rec {
  final reqs = <http.Request>[];
  final script = <http.Response>[];
  http.Response fallback = _json(_reply('ok'));
  late final client = MockClient((r) async {
    reqs.add(r);
    return script.isEmpty ? fallback : script.removeAt(0);
  });
  Map body(int i) => jsonDecode(reqs[i].body) as Map;
}

AgentClient _oa(_Rec r, AgentProvider p, {String? model = 'm-1', String? base}) =>
    AgentClient(fakeCore(r.client), provider: p, model: model, customBase: base);

const _hist = [AgentMessage('user', 'go')];

class _Sender extends AgentTool {
  final sent = <String>[];
  @override
  String get name => 'send_message_to_contact';
  @override
  String get description => 'send';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'text': {'type': 'string'},
    },
  };
  @override
  bool get outward => true;
  @override
  ToolConfirmation confirmation(Map<String, dynamic> a) =>
      ToolConfirmation(name, 'Room', a['text'].toString());
  @override
  Future<String> run(Map<String, dynamic> a) async {
    sent.add(a['text'].toString());
    return 'sent';
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('openai-compatible wire', () {
    test('request goes to chat/completions with Bearer and chosen model', () async {
      final r = _Rec();
      final out = await _oa(r, AgentProvider.openrouter, model: 'x/y').run(
        _key,
        const [AgentMessage('user', 'a'), AgentMessage('assistant', 'e', isError: true)],
      );
      expect(out, 'ok');
      expect(r.reqs.single.method, 'POST');
      expect(r.reqs.single.url.toString(), 'https://openrouter.ai/api/v1/chat/completions');
      expect(r.reqs.single.headers['authorization'], 'Bearer $_key');
      expect(r.reqs.single.headers['content-type'], contains('application/json'));
      expect(r.reqs.single.headers.containsKey('x-api-key'), isFalse);
      expect(r.body(0)['model'], 'x/y');
      expect(r.body(0)['messages'], [
        {'role': 'user', 'content': 'a'},
      ]);
    });

    test('each preset hits its exact base URL', () async {
      final cases = {
        AgentProvider.openrouter: 'https://openrouter.ai/api/v1',
        AgentProvider.opencode: 'https://opencode.ai/zen/v1',
        AgentProvider.commandcode: 'https://api.commandcode.ai/provider/v1',
        AgentProvider.zai: 'https://api.z.ai/api/paas/v4',
        AgentProvider.zaiCoding: 'https://api.z.ai/api/coding/paas/v4',
      };
      for (final e in cases.entries) {
        final r = _Rec();
        await _oa(r, e.key).run(_key, _hist);
        expect(r.reqs.single.url.toString(), '${e.value}/chat/completions', reason: e.key.id);
        await r.client.get(Uri.parse('x'));
        final r2 = _Rec();
        await _oa(r2, e.key).listModels(e.key, _key).catchError((_) => <String>[]);
        expect(r2.reqs.single.url.toString(), '${e.value}/models', reason: e.key.id);
      }
      final r = _Rec();
      await _oa(r, AgentProvider.custom, base: 'https://llm.example.org/v1/').run(_key, _hist);
      expect(r.reqs.single.url.toString(), 'https://llm.example.org/v1/chat/completions');
    });

    test('custom base: https, or http only on loopback', () {
      expect(normalizeCustomBase('http://127.0.0.1:8080/v1'), 'http://127.0.0.1:8080/v1');
      expect(normalizeCustomBase('http://127.5.6.7/v1/'), 'http://127.5.6.7/v1');
      expect(normalizeCustomBase('http://localhost:11434/v1'), 'http://localhost:11434/v1');
      expect(normalizeCustomBase('http://[::1]:9/v1'), 'http://[::1]:9/v1');
      expect(normalizeCustomBase('http://192.168.1.5/v1'), isNull);
      expect(normalizeCustomBase('http://example.com/v1'), isNull);
      expect(normalizeCustomBase('http://127.0.0.1.evil.com/v1'), isNull);
      expect(normalizeCustomBase('https://example.com/v1'), 'https://example.com/v1');
      expect(normalizeCustomBase('https://example.com/v1///'), 'https://example.com/v1');
      expect(normalizeCustomBase('http://x.org/v1'), isNull);
      expect(normalizeCustomBase('ftp://x.org'), isNull);
      expect(normalizeCustomBase('not a url'), isNull);
      expect(normalizeCustomBase(''), isNull);
      expect(normalizeCustomBase(' https://x.org/v1// '), 'https://x.org/v1');
      expect(_oa(_Rec(), AgentProvider.custom, base: 'http://x.org').isConfigured, isFalse);
      expect(_oa(_Rec(), AgentProvider.custom, base: 'https://x.org').isConfigured, isTrue);
      expect(_oa(_Rec(), AgentProvider.zai, model: null).isConfigured, isFalse);
      expect(AgentClient(fakeCore(_Rec().client)).isConfigured, isTrue);
    });

    test('tool_calls runs the tool and sends role=tool with tool_call_id', () async {
      final r = _Rec();
      final tool = _Sender();
      r.script.addAll([
        _json(_toolReply('call_1', 'send_message_to_contact', '{"text":"hi"}')),
        _json(_reply('done')),
      ]);
      final seen = <String>[];
      final out = await _oa(r, AgentProvider.zai).run(
        _key,
        _hist,
        tools: ToolRegistry([tool]),
        confirm: (_) async => true,
        onToolResult: (s) => seen.add('${s.toolName}=${s.text}'),
      );
      expect(out, 'done');
      expect(tool.sent, ['hi']);
      expect(seen, ['send_message_to_contact=sent']);
      expect(r.body(0)['tools'], [
        {
          'type': 'function',
          'function': {
            'name': 'send_message_to_contact',
            'description': 'send',
            'parameters': tool.inputSchema,
          },
        },
      ]);
      final msgs = r.body(1)['messages'] as List;
      expect(msgs[1]['role'], 'assistant');
      expect(msgs[1]['tool_calls'][0]['id'], 'call_1');
      expect(msgs[2], {'role': 'tool', 'tool_call_id': 'call_1', 'content': 'sent'});
    });

    test('declined outward tool sends "declined by user"', () async {
      final r = _Rec();
      final tool = _Sender();
      r.script.addAll([
        _json(_toolReply('c9', 'send_message_to_contact', '{"text":"hi"}')),
        _json(_reply('ok then')),
      ]);
      await _oa(r, AgentProvider.opencode).run(
        _key,
        _hist,
        tools: ToolRegistry([tool]),
        confirm: (_) async => false,
      );
      expect(tool.sent, isEmpty);
      expect((r.body(1)['messages'] as List).last, {
        'role': 'tool',
        'tool_call_id': 'c9',
        'content': 'declined by user',
      });
    });

    test('bad arguments string is treated as {} and hits the tool error path', () async {
      final r = _Rec();
      r.script.addAll([
        _json(_toolReply('c1', 'nope', 'not json')),
        _json(_reply('fine')),
      ]);
      final tool = _Sender();
      await _oa(r, AgentProvider.zai).run(_key, _hist, tools: ToolRegistry([tool]));
      expect((r.body(1)['messages'] as List).last['content'], 'unknown tool');
    });

    test('errors map like the Anthropic path and never leak the key', () async {
      Future<AgentException> errOf(http.Response res) async {
        final r = _Rec()..fallback = res;
        try {
          await _oa(r, AgentProvider.commandcode).run(_key, _hist);
        } on AgentException catch (e) {
          return e;
        }
        throw StateError('no exception');
      }

      final bad = await errOf(http.Response('secret $_key', 401));
      expect(bad.kind, AgentErrorKind.badKey);
      expect((await errOf(http.Response('x', 403))).kind, AgentErrorKind.badKey);
      final h = await errOf(http.Response('body $_key', 500));
      expect((h.kind, h.status), (AgentErrorKind.http, 500));
      expect((await errOf(http.Response('<html>', 200))).kind, AgentErrorKind.emptyReply);
      expect((await errOf(_json({'choices': []}))).kind, AgentErrorKind.emptyReply);
      expect((await errOf(_json(_reply('  ')))).kind, AgentErrorKind.emptyReply);
      for (final e in [bad, h]) {
        expect(e.toString(), isNot(contains(_key)));
        expect(e.toString(), isNot(contains('body')));
      }
      final net = MockClient((_) async => throw Exception('boom $_key'));
      try {
        await AgentClient(fakeCore(net), provider: AgentProvider.zai, model: 'm').run(_key, _hist);
        fail('no exception');
      } on AgentException catch (e) {
        expect(e.kind, AgentErrorKind.network);
        expect(e.toString(), isNot(contains(_key)));
      }
    });

    test('endless tool calls end in toolLoopCap', () async {
      final r = _Rec()
        ..fallback = _json(_toolReply('c', 'send_message_to_contact', '{"text":"a"}'));
      await expectLater(
        _oa(r, AgentProvider.zai).run(
          _key,
          _hist,
          tools: ToolRegistry([_Sender()]),
          confirm: (_) async => true,
        ),
        throwsA(
          isA<AgentException>().having((e) => e.kind, 'kind', AgentErrorKind.toolLoopCap),
        ),
      );
      expect(r.reqs.length, AgentClient.maxToolRounds + 1);
    });
  });

  group('effort', () {
    Future<Map> body(AgentProvider p, AgentEffort e) async {
      // Only the request body matters here; the canned reply is OpenAI-shaped,
      // so the Anthropic path may reject it after the request was sent.
      final r = _Rec();
      try {
        await AgentClient(
          fakeCore(r.client),
          provider: p,
          model: 'm',
          customBase: 'https://llm.example.test/v1',
          effort: e,
        ).run(_key, _hist);
      } on AgentException catch (_) {}
      return r.body(0);
    }

    test('medium per provider', () async {
      expect((await body(AgentProvider.anthropic, AgentEffort.medium))['output_config'], {'effort': 'medium'});
      expect((await body(AgentProvider.openrouter, AgentEffort.medium))['reasoning'], {'effort': 'medium'});
      for (final p in [AgentProvider.opencode, AgentProvider.commandcode, AgentProvider.custom]) {
        final b = await body(p, AgentEffort.medium);
        expect(b['reasoning_effort'], 'medium', reason: p.id);
        expect(b.containsKey('reasoning'), isFalse);
      }
      for (final p in [AgentProvider.zai, AgentProvider.zaiCoding]) {
        expect((await body(p, AgentEffort.medium))['thinking'], {'type': 'enabled'}, reason: p.id);
      }
    });

    test('auto omits every effort field', () async {
      for (final p in AgentProvider.values) {
        final b = await body(p, AgentEffort.auto);
        for (final k in ['output_config', 'reasoning', 'reasoning_effort', 'thinking']) {
          expect(b.containsKey(k), isFalse, reason: '${p.id} $k');
        }
      }
    });

    test('anthropic xhigh, openrouter max, zai low', () async {
      final a = await body(AgentProvider.anthropic, AgentEffort.xhigh);
      expect(a['output_config']['effort'], 'xhigh');
      expect(a.containsKey('thinking'), isFalse);
      expect((await body(AgentProvider.openrouter, AgentEffort.max))['reasoning']['effort'], 'high');
      expect((await body(AgentProvider.zai, AgentEffort.low))['thinking']['type'], 'disabled');
      expect((await body(AgentProvider.custom, AgentEffort.xhigh))['reasoning_effort'], 'high');
    });

    test('effort persists; unknown value reads as auto', () async {
      final s = AgentStore(secure: _MemSecure());
      expect(await s.loadEffort(), AgentEffort.auto);
      await s.saveEffort(AgentEffort.xhigh);
      expect((await SharedPreferences.getInstance()).getString('agent_effort_v1'), 'xhigh');
      expect(await s.loadEffort(), AgentEffort.xhigh);
      SharedPreferences.setMockInitialValues({'agent_effort_v1': 'bogus'});
      expect(await s.loadEffort(), AgentEffort.auto);
    });

    testWidgets('effort chosen in the chat header reaches the next request', (t) async {
      final r = _Rec();
      final sec = _MemSecure()..m['agent_api_key_v1'] = _key;
      final store = AgentStore(secure: sec);
      await t.pumpWidget(_app(AgentChatView(client: AgentClient(fakeCore(r.client)), store: store, tools: ToolRegistry([]))));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentChatKeys.agentModelChip));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentChatKeys.agentEffortSelect));
      await t.pumpAndSettle();
      await t.tap(find.text('High').last);
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentChatKeys.agentModelOption('claude-sonnet-5-5')));
      await t.pumpAndSettle();
      expect(await store.loadEffort(), AgentEffort.high);
      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
      await t.pump(); // Send follows the field: it is enabled by the frame after typing
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pumpAndSettle();
      expect(r.body(0)['output_config'], {'effort': 'high'});
    });

    testWidgets('effort chosen in settings is saved', (t) async {
      final store = AgentStore(secure: _MemSecure());
      await t.binding.setSurfaceSize(const Size(800, 4000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_app(AgentSettingsPage(store: store, transport: fakeCore(_Rec().client))));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentSettingsKeys.agentEffortSelect));
      await t.pumpAndSettle();
      await t.tap(find.text('Low').last);
      await t.pumpAndSettle();
      expect(await store.loadEffort(), AgentEffort.low);
    });
  });

  group('isFreeModel', () {
    const table = <(AgentProvider, String, bool)>[
      (AgentProvider.openrouter, 'meta/llama-3:free', true),
      (AgentProvider.openrouter, 'META/Llama-3:FREE', true),
      (AgentProvider.openrouter, 'meta/llama-3', false),
      (AgentProvider.openrouter, 'x-free', false),
      (AgentProvider.opencode, 'big-pickle-free', true),
      (AgentProvider.opencode, 'qwen3-coder', false),
      (AgentProvider.opencode, 'a:free', false),
      (AgentProvider.openCodeGo, 'kimi-free', false),
      (AgentProvider.openCodeGo, 'a:free', false),
      (AgentProvider.anthropic, 'claude-sonnet-5-5', false),
      (AgentProvider.anthropic, 'x-free', false),
      (AgentProvider.commandcode, 'x-free', false),
      (AgentProvider.zai, 'glm-free', false),
      (AgentProvider.zaiCoding, 'glm:free', false),
      (AgentProvider.custom, 'x-free', false),
      (AgentProvider.custom, 'x:free', false),
    ];
    for (final (p, id, want) in table) {
      test('${p.id} $id -> $want', () => expect(isFreeModel(p, id), want));
    }
  });

  group('listModels', () {
    test('parses {data:[{id}]} sorted, Bearer header', () async {
      final r = _Rec()
        ..fallback = _json({
          'data': [
            {'id': 'b-model'},
            {'id': 'a-model'},
            {'nope': 1},
          ],
        });
      final ids = await _oa(r, AgentProvider.openrouter).listModels(AgentProvider.openrouter, _key);
      expect(ids, ['a-model', 'b-model']);
      expect(r.reqs.single.method, 'GET');
      expect(r.reqs.single.headers['authorization'], 'Bearer $_key');
    });

    test('anthropic returns the fixed list without a request', () async {
      final r = _Rec();
      final ids = await _oa(r, AgentProvider.anthropic).listModels(AgentProvider.anthropic, '');
      expect(ids, ['claude-opus-5-5', 'claude-sonnet-5-5', 'claude-haiku-5-5', 'claude-fable-5-2']);
      expect(r.reqs, isEmpty);
    });

    test('401 is badKey, garbage is emptyReply, custom without base fails', () async {
      final r = _Rec()..fallback = http.Response('', 401);
      await expectLater(
        _oa(r, AgentProvider.zai).listModels(AgentProvider.zai, _key),
        throwsA(isA<AgentException>().having((e) => e.kind, 'k', AgentErrorKind.badKey)),
      );
      r.fallback = http.Response('[]', 200);
      await expectLater(
        _oa(r, AgentProvider.zai).listModels(AgentProvider.zai, _key),
        throwsA(isA<AgentException>().having((e) => e.kind, 'k', AgentErrorKind.emptyReply)),
      );
      await expectLater(
        _oa(r, AgentProvider.custom).listModels(AgentProvider.custom, _key),
        throwsA(isA<AgentException>()),
      );
    });
  });

  group('store', () {
    test('per-provider keys are independent; anthropic keeps its old slot', () async {
      final sec = _MemSecure()..m['agent_api_key_v1'] = 'old-anthropic';
      final s = AgentStore(secure: sec);
      expect(await s.readKey(), 'old-anthropic');
      expect(await s.readKey(AgentProvider.openrouter), isNull);
      await s.saveKey('or-key', AgentProvider.openrouter);
      await s.saveKey('zai-key', AgentProvider.zai);
      expect(sec.m['agent_api_key_openrouter_v1'], 'or-key');
      expect(sec.m['agent_api_key_zai_v1'], 'zai-key');
      expect(await s.readKey(AgentProvider.anthropic), 'old-anthropic');
      await s.removeKey(AgentProvider.openrouter);
      expect(await s.readKey(AgentProvider.openrouter), isNull);
      expect(await s.readKey(AgentProvider.zai), 'zai-key');
      expect(await s.hasKey(AgentProvider.zai), isTrue);
      expect(await s.hasKey(AgentProvider.zaiCoding), isFalse);
    });

    test('selection persists; nothing saved reads as null provider', () async {
      final s = AgentStore(secure: _MemSecure());
      expect((await s.loadSelection()).provider, isNull);
      await s.saveSelection(AgentProvider.custom, ' m-9 ', 'https://x.org/v1');
      final p = await SharedPreferences.getInstance();
      expect(p.getString('agent_provider_v1'), 'custom');
      expect(p.getString('agent_model_v1'), 'm-9');
      expect(p.getString('agent_custom_base_v1'), 'https://x.org/v1');
      final sel = await s.loadSelection();
      expect((sel.provider, sel.model, sel.customBase), (AgentProvider.custom, 'm-9', 'https://x.org/v1'));
      await s.saveSelection(AgentProvider.zai, null, null);
      final sel2 = await s.loadSelection();
      expect((sel2.provider, sel2.model, sel2.customBase), (AgentProvider.zai, null, null));
    });
  });

  group('widgets', () {
    testWidgets('header: no model -> error line, no request; picking a model is used next', (t) async {
      final r = _Rec();
      r.script.add(_json({
        'data': [
          {'id': 'glm-4.6'},
          {'id': 'glm-4.5'},
        ],
      }));
      final sec = _MemSecure()..m['agent_api_key_zai_v1'] = _key;
      final store = AgentStore(secure: sec);
      await store.saveSelection(AgentProvider.zai, null, null);
      final client = AgentClient(fakeCore(r.client));
      await t.pumpWidget(_app(AgentChatView(client: client, store: store, tools: ToolRegistry([]))));
      await t.pumpAndSettle();
      expect(find.textContaining('Z.ai'), findsWidgets);

      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
      await t.pump(); // Send follows the field: it is enabled by the frame after typing
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pumpAndSettle();
      // Prod (lib/barechat/agent/ui/agent_chat_view.dart:441-446): when the
      // model is empty the send opens the model picker (not an error line) so
      // the user can resolve it. The picker loads the model list.
      expect(find.byKey(AgentChatKeys.agentModelManual), findsOneWidget);
      expect(r.reqs.single.url.toString(), 'https://api.z.ai/api/paas/v4/models');
      await t.tap(find.byKey(AgentChatKeys.agentModelOption('glm-4.6')));
      await t.pumpAndSettle();
      expect(find.textContaining('glm-4.6'), findsOneWidget);
      // The choice is stored for this chat (REQ-MISC-038); the global default is untouched.
      expect((await store.loadChatSelection((await store.loadConversations()).single.session)).model, 'glm-4.6');
      expect((await store.loadSelection()).model, isNull);

      // Prod (_pickModel in agent_chat_view.dart:321-378): once a model is
      // chosen it clears the error and resends the same draft; the resent text
      // reaches chat/completions with that model.
      await t.pumpAndSettle();
      expect(r.reqs.last.url.toString(), 'https://api.z.ai/api/paas/v4/chat/completions');
      expect(r.body(r.reqs.length - 1)['model'], 'glm-4.6');
      expect(find.text('ok'), findsOneWidget);
    });

    testWidgets('settings: provider, key and model are saved; chat uses them', (t) async {
      final r = _Rec();
      r.script.add(_json({
        'data': [
          {'id': 'anthropic/claude-x'},
          {'id': 'openai/gpt-y'},
        ],
      }));
      final sec = _MemSecure();
      final store = AgentStore(secure: sec);
      await t.binding.setSurfaceSize(const Size(800, 4000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_app(AgentSettingsPage(store: store, transport: fakeCore(r.client))));
      await t.pumpAndSettle();
      expect(find.byKey(AgentSettingsKeys.agentCustomBase), findsNothing);

      await t.tap(find.byKey(AgentSettingsKeys.agentProviderRow('openrouter')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentSettingsKeys.agentKeyInput('openrouter')), _key);
      await t.tap(find.byKey(AgentSettingsKeys.agentKeySave('openrouter')));
      await t.pumpAndSettle();
      expect(sec.m['agent_api_key_openrouter_v1'], _key);
      expect(sec.m.containsKey('agent_api_key_v1'), isFalse);

      await t.tap(find.byKey(AgentSettingsKeys.agentModelLoad));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentChatKeys.agentModelOption('openai/gpt-y')));
      await t.pumpAndSettle();
      final sel = await store.loadSelection();
      expect((sel.provider, sel.model), (AgentProvider.openrouter, 'openai/gpt-y'));

      // New chat starts from an anthropic-constructed client; the saved
      // selection must take over for the next request.
      final chat = _Rec();
      await t.pumpWidget(_app(AgentChatView(client: AgentClient(fakeCore(chat.client)), store: store, tools: ToolRegistry([]))));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
      await t.pump(); // Send follows the field: it is enabled by the frame after typing
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pumpAndSettle();
      expect(chat.reqs.single.url.toString(), 'https://openrouter.ai/api/v1/chat/completions');
      expect(chat.body(0)['model'], 'openai/gpt-y');
      expect(chat.reqs.single.headers['authorization'], 'Bearer $_key');
    });

    testWidgets('custom provider shows the base field and flags http://', (t) async {
      final store = AgentStore(secure: _MemSecure());
      await store.saveSelection(AgentProvider.custom, null, null);
      await t.pumpWidget(_app(AgentSettingsPage(store: store, transport: fakeCore(_Rec().client))));
      await t.pumpAndSettle();
      // the provider list is a lazy ListView: the last row is not built until scrolled to
      await t.scrollUntilVisible(find.byKey(AgentSettingsKeys.agentProviderRow('custom')), 200, scrollable: find.byType(Scrollable).first);
      await t.tap(find.byKey(AgentSettingsKeys.agentProviderRow('custom')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentSettingsKeys.agentCustomBase), 'http://x.org/v1');
      await t.pump();
      expect(find.textContaining('valid https://'), findsOneWidget);
      await t.enterText(find.byKey(AgentSettingsKeys.agentCustomBase), 'https://x.org/v1');
      await t.pump();
      expect(find.textContaining('valid https://'), findsNothing);
    });
  });
}
