// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The agent's request keeps its prompt prefix identical from one request to the
// next and asks the provider to cache it: tools in one order whatever the order
// they were found in, the conversation only appended to, a breakpoint on the
// last tool and at the end of the conversation (Anthropic), one on the last
// user turn (OpenRouter with an Anthropic model). The token counts the provider
// reports come back through onUsage and show under the chat.
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_fake_core.dart';

const _key = 'sk-test-fake';

class _Tool extends AgentTool {
  _Tool(this.name);
  @override
  final String name;
  @override
  String get description => 'tool $name';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'q': {'type': 'string'},
    },
  };
  @override
  Future<String> run(Map<String, dynamic> args) async => 'ran $name';
}

ToolRegistry _tools(List<String> names) => ToolRegistry([for (final n in names) _Tool(n)]);

http.Response _anthropic(
  List<Map<String, dynamic>> content, {
  Map<String, dynamic>? usage,
}) => http.Response(
  jsonEncode({'content': content, if (usage != null) 'usage': usage}),
  200,
);

http.Response _openai(Map<String, dynamic> message, {Map<String, dynamic>? usage}) => http.Response(
  jsonEncode({
    'choices': [
      {'message': message},
    ],
    if (usage != null) 'usage': usage,
  }),
  200,
);

/// A client whose requests are collected in [bodies]; every answer is [answer].
(AgentClient, List<Map<String, dynamic>>) _client(
  http.Response Function(int call) answer, {
  AgentProvider provider = AgentProvider.anthropic,
  String? model,
  bool promptCache = true,
  AgentCacheTtl ttl = AgentCacheTtl.oneHour,
}) {
  final bodies = <Map<String, dynamic>>[];
  final c = AgentClient(
    fakeCore(MockClient((r) async {
      bodies.add(jsonDecode(r.body) as Map<String, dynamic>);
      return answer(bodies.length - 1);
    })),
    provider: provider,
    model: model,
    customBase: provider == AgentProvider.custom ? 'https://example.test/v1' : null,
    promptCache: promptCache,
    cacheTtl: ttl,
  );
  return (c, bodies);
}

void main() {
  group('Anthropic request', () {
    test('automatic caching on the conversation and a breakpoint on the last tool, one hour', () async {
      final (c, bodies) = _client((_) => _anthropic([{'type': 'text', 'text': 'ok'}]));
      await c.run(_key, const [AgentMessage('user', 'hi')], tools: _tools(['b_tool', 'a_tool', 'c_tool']));
      final b = bodies.single;
      expect(b['cache_control'], {'type': 'ephemeral', 'ttl': '1h'});
      final tools = (b['tools'] as List).cast<Map>();
      expect([for (final t in tools) t['name']], ['a_tool', 'b_tool', 'c_tool']);
      expect(tools.last['cache_control'], {'type': 'ephemeral', 'ttl': '1h'});
      expect([for (final t in tools.take(2)) t.containsKey('cache_control')], [false, false]);
      expect(b['messages'], [
        {'role': 'user', 'content': 'hi'},
      ], reason: 'the messages are sent as they are; the breakpoint is the automatic one');
    });

    test('the tools are the same bytes whatever order they were found in', () async {
      final (c1, b1) = _client((_) => _anthropic([{'type': 'text', 'text': 'ok'}]));
      final (c2, b2) = _client((_) => _anthropic([{'type': 'text', 'text': 'ok'}]));
      await c1.run(_key, const [AgentMessage('user', 'hi')], tools: _tools(['x', 'm', 'a']));
      await c2.run(_key, const [AgentMessage('user', 'hi')], tools: _tools(['a', 'x', 'm']));
      expect(jsonEncode(b1.single['tools']), jsonEncode(b2.single['tools']));
    });

    test('five minutes is the default of the provider: no ttl field', () async {
      final (c, bodies) = _client((_) => _anthropic([{'type': 'text', 'text': 'ok'}]), ttl: AgentCacheTtl.fiveMinutes);
      await c.run(_key, const [AgentMessage('user', 'hi')], tools: _tools(['a']));
      expect(bodies.single['cache_control'], {'type': 'ephemeral'});
      expect(((bodies.single['tools'] as List).last as Map)['cache_control'], {'type': 'ephemeral'});
    });

    test('with promptCache off nothing asks for caching', () async {
      final (c, bodies) = _client((_) => _anthropic([{'type': 'text', 'text': 'ok'}]), promptCache: false);
      await c.run(_key, const [AgentMessage('user', 'hi')], tools: _tools(['a', 'b']));
      expect(bodies.single.containsKey('cache_control'), isFalse);
      expect(jsonEncode(bodies.single['tools']), isNot(contains('cache_control')));
    });

    test('no tools: only the automatic breakpoint', () async {
      final (c, bodies) = _client((_) => _anthropic([{'type': 'text', 'text': 'ok'}]));
      await c.send(_key, const [AgentMessage('user', 'hi')]);
      expect(bodies.single['cache_control'], isNotNull);
      expect(bodies.single.containsKey('tools'), isFalse);
    });

    test('the next turn extends the previous request byte for byte, so the provider can read its cache', () async {
      final (c, bodies) = _client((_) => _anthropic([{'type': 'text', 'text': 'answer'}]));
      final registry = _tools(['a_tool', 'b_tool']);
      final turn1 = [const AgentMessage('user', 'one')];
      await c.run(_key, turn1, tools: registry);
      final turn2 = [...turn1, const AgentMessage('assistant', 'answer'), const AgentMessage('user', 'two')];
      await c.run(_key, turn2, tools: registry);
      expect(jsonEncode(bodies[1]['tools']), jsonEncode(bodies[0]['tools']));
      final first = (bodies[0]['messages'] as List).map(jsonEncode).toList();
      final second = (bodies[1]['messages'] as List).map(jsonEncode).toList();
      expect(second.take(first.length).toList(), first, reason: 'the history is only appended to');
      expect(second.length, first.length + 2);
    });

    test('inside a turn each tool round extends the one before it', () async {
      final (c, bodies) = _client((i) => i == 0
          ? _anthropic([
              {'type': 'tool_use', 'id': 't1', 'name': 'a_tool', 'input': {'q': 'x'}},
            ])
          : _anthropic([{'type': 'text', 'text': 'done'}]));
      await c.run(_key, const [AgentMessage('user', 'go')], tools: _tools(['a_tool']));
      expect(bodies.length, 2);
      final first = (bodies[0]['messages'] as List).map(jsonEncode).toList();
      final second = (bodies[1]['messages'] as List).map(jsonEncode).toList();
      expect(second.take(first.length).toList(), first);
      expect(second.length, first.length + 2, reason: 'the assistant tool_use and the user tool_result');
      expect(jsonEncode(bodies[1]['tools']), jsonEncode(bodies[0]['tools']));
      expect(bodies[1]['cache_control'], bodies[0]['cache_control']);
    });

    test('a changed effort is the only thing a turn may change besides the conversation', () async {
      final (c, bodies) = _client((_) => _anthropic([{'type': 'text', 'text': 'ok'}]));
      await c.run(_key, const [AgentMessage('user', 'hi')], tools: _tools(['a']));
      await c.run(_key, const [AgentMessage('user', 'hi')], tools: _tools(['a']));
      expect(jsonEncode(bodies[1]), jsonEncode(bodies[0]), reason: 'same input, same request, byte for byte');
    });
  });

  group('usage', () {
    test('Anthropic: the three input counts add up to the whole prompt', () {
      final u = AgentUsage.fromAnthropic({
        'input_tokens': 10,
        'cache_read_input_tokens': 90,
        'cache_creation_input_tokens': 5,
        'output_tokens': 7,
      });
      expect(u.inputTokens, 105);
      expect(u.cachedTokens, 90);
      expect(u.cacheWriteTokens, 5);
      expect(u.outputTokens, 7);
      expect(u.cachedShare, closeTo(90 / 105, 1e-9));
    });

    test('OpenAI style: cached tokens from the details, or from the DeepSeek field', () {
      final a = AgentUsage.fromOpenai({
        'prompt_tokens': 200,
        'completion_tokens': 20,
        'prompt_tokens_details': {'cached_tokens': 150, 'cache_write_tokens': 30},
      });
      expect([a.inputTokens, a.cachedTokens, a.cacheWriteTokens, a.outputTokens], [200, 150, 30, 20]);
      final b = AgentUsage.fromOpenai({'prompt_tokens': 100, 'prompt_cache_hit_tokens': 64, 'completion_tokens': 3});
      expect([b.inputTokens, b.cachedTokens], [100, 64]);
    });

    test('a provider that reports nothing gives an empty usage, never a crash', () {
      expect(AgentUsage.fromAnthropic(null).isEmpty, isTrue);
      expect(AgentUsage.fromOpenai('x').isEmpty, isTrue);
      expect(AgentUsage.fromOpenai({'prompt_tokens': 'many'}).inputTokens, 0);
      expect(AgentUsage.none.cachedShare, 0);
    });

    test('onUsage is called once for every request of a run', () async {
      final (c, _) = _client((i) => i == 0
          ? _anthropic([
              {'type': 'tool_use', 'id': 't1', 'name': 'a_tool', 'input': <String, dynamic>{}},
            ], usage: {'input_tokens': 100, 'cache_creation_input_tokens': 400, 'output_tokens': 10})
          : _anthropic([{'type': 'text', 'text': 'done'}], usage: {'input_tokens': 20, 'cache_read_input_tokens': 500, 'output_tokens': 5}));
      final seen = <AgentUsage>[];
      var total = AgentUsage.none;
      await c.run(_key, const [AgentMessage('user', 'go')], tools: _tools(['a_tool']), onUsage: (u) {
        seen.add(u);
        total += u;
      });
      expect(seen.length, 2);
      expect(seen[0].cacheWriteTokens, 400);
      expect(seen[1].cachedTokens, 500);
      expect(total.inputTokens, 1020);
      expect(total.cachedTokens, 500);
      expect(total.outputTokens, 15);
    });

    test('the OpenAI wire reports usage too', () async {
      final (c, _) = _client((_) => _openai({'content': 'hi'}, usage: {'prompt_tokens': 50, 'completion_tokens': 2, 'prompt_tokens_details': {'cached_tokens': 32}}),
          provider: AgentProvider.custom, model: 'm');
      final seen = <AgentUsage>[];
      await c.run(_key, const [AgentMessage('user', 'x')], onUsage: seen.add);
      expect(seen.single.cachedTokens, 32);
      expect(seen.single.inputTokens, 50);
    });

    test('token labels are short', () {
      expect(agentTokensLabel(0), '0');
      expect(agentTokensLabel(950), '950');
      expect(agentTokensLabel(1000), '1k');
      expect(agentTokensLabel(12400), '12.4k');
      expect(agentTokensLabel(105000), '105k');
    });
  });

  group('OpenRouter with an Anthropic model', () {
    Future<Map<String, dynamic>> request(AgentProvider p, String model, {bool cache = true}) async {
      final (c, bodies) = _client((_) => _openai({'content': 'ok'}), provider: p, model: model, promptCache: cache);
      await c.run(_key, const [
        AgentMessage('user', 'first'),
        AgentMessage('assistant', 'reply'),
        AgentMessage('user', 'second'),
      ]);
      return bodies.single;
    }

    test('the last user turn carries the breakpoint, the earlier turns stay plain', () async {
      final b = await request(AgentProvider.openrouter, 'anthropic/claude-sonnet-5-5');
      final m = (b['messages'] as List).cast<Map>();
      expect(m[0]['content'], 'first');
      expect(m[1]['content'], 'reply');
      expect(m[2]['content'], [
        {'type': 'text', 'text': 'second', 'cache_control': {'type': 'ephemeral'}},
      ]);
    });

    test('any other route is sent as it was: implicit caching needs a stable prefix, not a field', () async {
      for (final (p, model) in [
        (AgentProvider.openrouter, 'openai/gpt-5'),
        (AgentProvider.custom, 'anthropic/claude-x'),
        (AgentProvider.zai, 'glm-5'),
      ]) {
        final b = await request(p, model);
        expect(jsonEncode(b), isNot(contains('cache_control')), reason: '$p $model');
        expect((b['messages'] as List).last, {'role': 'user', 'content': 'second'});
      }
    });

    test('switched off, not even OpenRouter gets a breakpoint', () async {
      final b = await request(AgentProvider.openrouter, 'anthropic/claude-sonnet-5-5', cache: false);
      expect(jsonEncode(b), isNot(contains('cache_control')));
    });

    test('the tools of an OpenAI-style request are in name order as well', () async {
      final (c, bodies) = _client((_) => _openai({'content': 'ok'}), provider: AgentProvider.custom, model: 'm');
      await c.run(_key, const [AgentMessage('user', 'x')], tools: _tools(['z', 'b', 'k']));
      expect([for (final t in bodies.single['tools'] as List) ((t as Map)['function'] as Map)['name']], ['b', 'k', 'z']);
    });
  });

  group('usage line in the chat', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<void> open(WidgetTester t, http.Response Function() answer) async {
      final store = AgentStore(secure: _Mem()..m['agent_api_key_v1'] = _key);
      await t.pumpWidget(MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: AgentChatView(client: AgentClient(fakeCore(MockClient((_) async => answer()))), store: store),
      ));
      await t.pumpAndSettle();
    }

    Future<void> say(WidgetTester t) async {
      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
      await t.pump();
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pumpAndSettle();
    }

    testWidgets('after an answer the chat says how much of the prompt came from the cache', (t) async {
      await open(t, () => _anthropic([{'type': 'text', 'text': 'hi'}], usage: {'input_tokens': 20, 'cache_read_input_tokens': 12400, 'output_tokens': 85}));
      expect(find.byKey(const ValueKey('agentUsage')), findsNothing);
      await say(t);
      expect(find.text('hi'), findsOneWidget);
      expect(find.text('12.4k in · 12.4k from cache · 85 out'), findsOneWidget);
    });

    testWidgets('a provider that reports no usage leaves the chat as it was', (t) async {
      await open(t, () => _anthropic([{'type': 'text', 'text': 'hi'}]));
      await say(t);
      expect(find.text('hi'), findsOneWidget);
      expect(find.byKey(const ValueKey('agentUsage')), findsNothing);
    });
  });
}

class _Mem extends FlutterSecureStorage {
  _Mem();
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
