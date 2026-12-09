import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'agent_fake_core.dart';

const _key = 'sk-test-fake';

void main() {
  test('request shape and response parsing', () async {
    late http.Request seen;
    final c = AgentClient(
      fakeCore(MockClient((r) async {
        seen = r;
        return http.Response(
          jsonEncode({
            'content': [
              {'type': 'text', 'text': 'hi '},
              {'type': 'text', 'text': 'there'},
            ],
          }),
          200,
        );
      })),
    );
    final out = await c.send(_key, const [
      AgentMessage('user', 'a'),
      AgentMessage('assistant', 'b'),
      AgentMessage('assistant', 'boom', isError: true),
      AgentMessage('user', 'c'),
    ]);
    expect(out, 'hi there');
    expect(seen.method, 'POST');
    expect(seen.url.toString(), 'https://api.anthropic.com/v1/messages');
    expect(seen.headers['x-api-key'], _key);
    expect(seen.headers['anthropic-version'], '2023-06-01');
    expect(seen.headers['content-type'], contains('application/json'));
    final body = jsonDecode(seen.body) as Map;
    expect(body['model'], 'claude-sonnet-5-5');
    expect(body['messages'], [
      {'role': 'user', 'content': 'a'},
      {'role': 'assistant', 'content': 'b'},
      {'role': 'user', 'content': 'c'},
    ]);
    expect(body.containsKey('stream'), isFalse);
  });

  Future<AgentException> fail(http.Client h) async {
    try {
      await AgentClient(fakeCore(h)).send(_key, const [AgentMessage('user', 'x')]);
    } on AgentException catch (e) {
      return e;
    }
    fail_('no exception');
    throw StateError('unreachable');
  }

  test('401 maps to badKey', () async {
    final e = await fail(MockClient((_) async => http.Response('{}', 401)));
    expect(e.kind, AgentErrorKind.badKey);
  });

  test('529 and 500 map to http with status', () async {
    for (final s in [529, 500]) {
      final e = await fail(MockClient((_) async => http.Response('x', s)));
      expect(e.kind, AgentErrorKind.http);
      expect(e.status, s);
    }
  });

  test('network exception maps to network and hides the key', () async {
    final e = await fail(
      MockClient((_) async => throw const SocketException('sk-test-fake')),
    );
    expect(e.kind, AgentErrorKind.network);
    expect(e.toString(), isNot(contains(_key)));
  });

  test('empty content maps to emptyReply', () async {
    final e = await fail(
      MockClient((_) async => http.Response('{"content":[]}', 200)),
    );
    expect(e.kind, AgentErrorKind.emptyReply);
  });

  test('no log line contains the key', () async {
    final lines = <String>[];
    final old = debugPrint;
    debugPrint = (m, {wrapWidth}) => lines.add(m ?? '');
    addTearDown(() => debugPrint = old);
    await fail(MockClient((_) async => throw Exception(_key)));
    await fail(MockClient((_) async => http.Response(_key, 401)));
    expect(lines.where((l) => l.contains(_key)), isEmpty);
  });
}

void fail_(String m) => throw TestFailure(m);
