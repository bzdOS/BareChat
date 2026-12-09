import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_fake_core.dart';

// REQ-MISC-035

const _key = 'sk-go-fake-key-4242';
const _body = 'OpenCode Go subscription required. EntitlementError';

http.Response _ok(Object o) => http.Response(
  jsonEncode(o),
  200,
  headers: {'content-type': 'application/json'},
);

Map _reply(String t) => {
  'choices': [
    {
      'message': {'role': 'assistant', 'content': t},
    },
  ],
};

AgentClient _client(
  List<http.Request> reqs,
  AgentProvider p, {
  http.Response? res,
}) => AgentClient(
  fakeCore(MockClient((r) async {
    reqs.add(r);
    return res ?? _ok(_reply('ok'));
  })),
  provider: p,
  model: 'm',
  appVersion: '1.2.3',
  sessionId: 'sess-abc',
);

final _hist = [const AgentMessage('user', 'hi')];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('preset is registered with its own endpoint and key', () {
    final p = AgentProvider.byId('opencode_go');
    expect(p, AgentProvider.openCodeGo);
    expect(p.title, 'OpenCode Go');
    expect(p.wire, AgentWire.openaiChat);
    expect(p.baseUrl, 'https://opencode.ai/inference/go/openai/v1');
    expect(p.keyName, 'agent_api_key_opencode_go_v1');
    expect(p.defaultModel, isNull);
    expect(p.listsModels, isTrue);
    expect(
      effortFields(p, AgentEffort.high),
      {'reasoning_effort': 'high'},
    );
  });

  test('Go chat request: endpoint, Bearer, User-Agent, same session id', () async {
    final reqs = <http.Request>[];
    final c = _client(reqs, AgentProvider.openCodeGo);
    await c.send(_key, _hist);
    await c.send(_key, _hist);
    expect(reqs, hasLength(2));
    for (final r in reqs) {
      expect(
        r.url.toString(),
        'https://opencode.ai/inference/go/openai/v1/chat/completions',
      );
      expect(r.headers['authorization'], 'Bearer $_key');
      expect(r.headers['user-agent'], startsWith('BareChat/'));
      expect(r.headers['user-agent'], 'BareChat/1.2.3');
      expect(r.headers['x-opencode-session'], 'sess-abc');
    }
  });

  test('other providers carry neither Go header', () async {
    for (final p in [AgentProvider.opencode, AgentProvider.openrouter]) {
      final reqs = <http.Request>[];
      await _client(reqs, p).send(_key, _hist);
      expect(reqs, hasLength(1));
      expect(reqs.single.headers.containsKey('x-opencode-session'), isFalse);
      expect(reqs.single.headers.containsKey('user-agent'), isFalse);
    }
  });

  test('Go models request carries User-Agent but no session', () async {
    final reqs = <http.Request>[];
    await _client(reqs, AgentProvider.openCodeGo, res: _ok({'data': []}))
        .listModels(AgentProvider.openCodeGo, _key);
    expect(reqs.single.method, 'GET');
    expect(reqs.single.headers['user-agent'], 'BareChat/1.2.3');
    expect(reqs.single.headers.containsKey('x-opencode-session'), isFalse);
  });

  test('403 on Go is noSubscription and leaks neither key nor body', () async {
    final reqs = <http.Request>[];
    final c = _client(
      reqs,
      AgentProvider.openCodeGo,
      res: http.Response(_body, 403),
    );
    try {
      await c.send(_key, _hist);
      fail('expected AgentException');
    } on AgentException catch (e) {
      expect(e.kind, AgentErrorKind.noSubscription);
      expect(e.status, 403);
      for (final s in [e.toString(), '$e']) {
        expect(s.contains(_key), isFalse);
        expect(s.contains('EntitlementError'), isFalse);
        expect(s.contains('subscription required'), isFalse);
      }
    }
  });

  test('403 on another provider stays badKey', () async {
    final c = _client(
      <http.Request>[],
      AgentProvider.opencode,
      res: http.Response(_body, 403),
    );
    expect(
      c.send(_key, _hist),
      throwsA(
        isA<AgentException>().having((e) => e.kind, 'kind', AgentErrorKind.badKey),
      ),
    );
  });

  test('Go /models drops decision, embedding and -free ids', () async {
    final ids = [
      'glm-5.3',
      'claude-haiku-5-5',
      'router-decision-1',
      'text-embedding-3',
      'minimax-free',
      'kimi-free',
    ];
    final c = _client(
      <http.Request>[],
      AgentProvider.openCodeGo,
      res: _ok({
        'data': [
          for (final i in ids) {'id': i},
        ],
      }),
    );
    expect(
      await c.listModels(AgentProvider.openCodeGo, _key),
      ['claude-haiku-5-5', 'glm-5.3'],
    );
    // other providers are not filtered
    final z = _client(
      <http.Request>[],
      AgentProvider.opencode,
      res: _ok({
        'data': [
          for (final i in ids) {'id': i},
        ],
      }),
    );
    expect(await z.listModels(AgentProvider.opencode, _key), hasLength(6));
  });

  test('a conversation keeps its session id across store reload and gets a new one on Clear', () async {
    final id = AgentStore.newId();
    final a = AgentStore.newId();
    expect(a, matches(RegExp(r'^[0-9a-f]{32}$')));
    final said = [const AgentMessage('user', 'hi')];
    await AgentStore().saveConversation(id, a, said);
    expect((await AgentStore().conversation(id))!.session, a);
    final b = AgentStore.newId();
    expect(b, isNot(a));
    await AgentStore().saveConversation(id, b, said);
    expect((await AgentStore().conversation(id))!.session, b);
    expect((await AgentStore().loadConversations()).single.id, id, reason: 'the row is the same one');
  });
}
