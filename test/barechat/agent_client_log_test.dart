// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Why an agent reply came back empty, how the reply limit reaches the request,
// and what the client writes to the log while it runs (and never writes).
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'agent_fake_core.dart';

const _key = 'sk-very-secret-key-123';
const _said = 'my private sentence about Anna';
const _result = 'tool result with private room names';

http.Response _json(Object o) =>
    http.Response(jsonEncode(o), 200, headers: {'content-type': 'application/json'});

Map _openai({String? content, String? finish, List<Map>? calls, Map? usage}) => {
  'choices': [
    {
      'finish_reason': finish,
      'message': {
        'role': 'assistant',
        'content': content,
        if (calls != null) 'tool_calls': calls,
        // What a thinking model sends beside the answer: kept apart from it.
        'reasoning_content': 'thinking about $_said',
      },
    },
  ],
  if (usage != null) 'usage': usage,
};

Map _call(String id, String name, String args) => {
  'id': id,
  'type': 'function',
  'function': {'name': name, 'arguments': args},
};

class _Echo extends AgentTool {
  @override
  String get name => 'echo';
  @override
  String get description => 'echo';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'text': {'type': 'string'},
    },
  };
  @override
  Future<String> run(Map<String, dynamic> args) async => _result;
}

AgentClient _go(List<http.Request> reqs, List<http.Response> script) => AgentClient(
  fakeCore(MockClient((r) async {
    reqs.add(r);
    return script.removeAt(0);
  })),
  provider: AgentProvider.openCodeGo,
  model: 'm',
);

Future<AgentException> _fails(AgentClient c) async {
  try {
    await c.run(_key, const [AgentMessage('user', _said)]);
  } on AgentException catch (e) {
    return e;
  }
  throw StateError('no exception');
}

void main() {
  late List<Map<String, Object?>> events;
  setUp(() async {
    await AgentLog.reset();
    events = [];
    AgentLog.tap = events.add;
  });
  tearDown(AgentLog.reset);

  Iterable<Map<String, Object?>> named(String ev) => events.where((e) => e['ev'] == ev);

  group('why a reply is empty', () {
    test('cut off at the limit with no text: outOfTokens, not "empty"', () async {
      final e = await _fails(_go([], [_json(_openai(content: '', finish: 'length'))]));
      expect(e.kind, AgentErrorKind.outOfTokens);
    });

    test('a reply that just stopped with no text stays emptyReply', () async {
      final e = await _fails(_go([], [_json(_openai(content: '', finish: 'stop'))]));
      expect(e.kind, AgentErrorKind.emptyReply);
    });

    test('cut off but with some text: the text is returned as it is', () async {
      final out = await _go([], [_json(_openai(content: 'half an ans', finish: 'length'))])
          .run(_key, const [AgentMessage('user', 'x')]);
      expect(out, 'half an ans');
    });

    test('Anthropic: stop_reason max_tokens with no text is outOfTokens', () async {
      final c = AgentClient(fakeCore(MockClient((_) async => _json({
        'stop_reason': 'max_tokens',
        'content': [
          {'type': 'thinking', 'thinking': 'hmm'},
        ],
      }))));
      final e = await _fails(c);
      expect(e.kind, AgentErrorKind.outOfTokens);
    });

    test('the empty reply is logged with what the provider said, so the cause can be read', () async {
      await _fails(_go([], [
        _json(_openai(content: '', finish: 'length', usage: {
          'prompt_tokens': 6000,
          'completion_tokens': 1024,
          'completion_tokens_details': {'reasoning_tokens': 1024},
        })),
      ]));
      final w = named('reply_empty').single;
      expect(w['lvl'], 'warn');
      expect(w['finish_reason'], 'length');
      expect(w['message_keys'], contains('reasoning_content'));
      expect(w['text_chars'], 0);
      expect((w['usage']! as Map)['completion_tokens_details.reasoning_tokens'], 1024);
      expect(named('run_failed').single['kind'], 'outOfTokens');
    });
  });

  group('the reply limit', () {
    test('goes into the request as max_tokens: the default, then what was set', () async {
      final reqs = <http.Request>[];
      final c = _go(reqs, [
        _json(_openai(content: 'a', finish: 'stop')),
        _json(_openai(content: 'b', finish: 'stop')),
      ]);
      await c.run(_key, const [AgentMessage('user', 'x')]);
      c.maxTokens = 2048;
      await c.run(_key, const [AgentMessage('user', 'x')]);
      expect(jsonDecode(reqs[0].body)['max_tokens'], AgentClient.defaultMaxTokens);
      expect(jsonDecode(reqs[1].body)['max_tokens'], 2048);
    });

    test('the default is not the 1024 that thinking models used up', () {
      expect(AgentClient.defaultMaxTokens, greaterThan(1024));
    });
  });

  group('the log of a run', () {
    test('a run with a tool: start, http, reply, tool, reply, end - with the numbers', () async {
      final c = _go([], [
        _json(_openai(finish: 'tool_calls', calls: [_call('c1', 'echo', '{"text":"$_said"}')], usage: {'prompt_tokens': 10, 'completion_tokens': 5})),
        _json(_openai(content: 'done', finish: 'stop', usage: {'prompt_tokens': 20, 'completion_tokens': 2})),
      ]);
      c.maxTokens = 4000;
      await c.run(_key, const [AgentMessage('user', _said)], tools: ToolRegistry([_Echo()]));

      final start = named('run_start').single;
      expect(start['provider'], 'opencode_go');
      expect(start['max_tokens'], 4000);
      expect(start['tools'], 1);
      expect(start['history'], 1);

      expect(named('http'), hasLength(2));
      expect(named('http').first['status'], 200);
      expect(named('http').first['target'], contains('opencode.ai'));

      final replies = named('reply').toList();
      expect(replies, hasLength(2));
      expect(replies[0]['finish_reason'], 'tool_calls');
      expect(replies[0]['tool_calls'], 1);
      expect(replies[1]['text_chars'], 4);

      final tool = named('ran').single;
      expect(tool['name'], 'echo');
      expect(tool['args'], ['text']);
      expect(tool['result_chars'], _result.length);

      expect(named('run_end').single['text_chars'], 4);
      expect(events.map((e) => e['ev']).toList(), [
        'run_start', 'http', 'reply', 'ran', 'http', 'reply', 'run_end',
      ]);
    });

    test('a refused tool and a failed request are logged as such', () async {
      final c = _go([], [
        _json(_openai(finish: 'tool_calls', calls: [_call('c1', 'nope', '{}')])),
        http.Response('{}', 500),
      ]);
      await expectLater(
        c.run(_key, const [AgentMessage('user', 'x')], tools: ToolRegistry([_Echo()])),
        throwsA(isA<AgentException>()),
      );
      expect(named('refused').single['name'], 'nope');
      final h = named('http').last;
      expect(h['status'], 500);
      expect(h['error_kind'], 'http');
      final failed = named('run_failed').single;
      expect(failed['kind'], 'http');
      expect(failed['status'], 500);
    });

    test('never the key, the user\'s words, what the model thought or a tool result', () async {
      final c = _go([], [
        _json(_openai(finish: 'tool_calls', calls: [_call('c1', 'echo', '{"text":"$_said"}')])),
        _json(_openai(content: 'an answer with $_said', finish: 'stop')),
      ]);
      await c.run(_key, const [AgentMessage('user', _said)], tools: ToolRegistry([_Echo()]));
      final all = jsonEncode(events);
      expect(all, isNot(contains(_key)));
      expect(all, isNot(contains('sk-')));
      expect(all, isNot(contains('Anna')));
      expect(all, isNot(contains('private')));
      expect(all, isNot(contains('thinking about')));
    });
  });
}
