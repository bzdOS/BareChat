// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_step_row.dart'
    show AgentTypingPill;
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'sk-test-fake';
const _hist = [AgentMessage('user', 'hi')];
const _small = Duration(milliseconds: 300);
// Guard: a missing timeout must fail by this deadline, not hang the suite.
const _guard = Duration(seconds: 5);

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{};
  @override
  Future<String?> read({
    required String key,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) async => m[key];
  @override
  Future<void> write({
    required String key,
    required String? value,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) async {
    m[key] = value!;
  }

  @override
  Future<void> delete({
    required String key,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) async {
    m.remove(key);
  }
}

/// A local server on a real socket. [onRequest] decides how to (not) answer.
Future<HttpServer> _serve(Future<void> Function(HttpRequest) onRequest) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((r) => unawaited(onRequest(r).catchError((_) {})));
  return s;
}

AgentClient _client(HttpServer s, http.Client h) => AgentClient(
  h,
  provider: AgentProvider.custom,
  model: 'm',
  customBase: 'http://127.0.0.1:${s.port}/v1',
  headersTimeout: _small,
  idleTimeout: _small,
);

Future<AgentErrorKind> _failKind(AgentClient c) async {
  try {
    await c.send(_key, _hist).timeout(_guard);
  } on AgentException catch (e) {
    return e.kind;
  }
  fail('expected an AgentException');
}

const _ok = '{"choices":[{"message":{"content":"fine"}}]}';

void main() {
  // flutter_test turns every HttpClient into a 400 stub; these tests need real sockets.
  setUpAll(() => HttpOverrides.global = null);
  test(
    'server accepts and never answers: network error by the timeout',
    () async {
      final hold = <HttpRequest>[];
      final s = await _serve((r) async {
        await r.drain<void>();
        hold.add(r); // never answer
      });
      final h = http.Client();
      addTearDown(() async {
        h.close();
        await s.close(force: true);
      });
      final sw = Stopwatch()..start();
      expect(await _failKind(_client(s, h)), AgentErrorKind.network);
      expect(sw.elapsed, lessThan(_guard));
    },
  );

  test('headers sent, then the body stalls: idle timeout error', () async {
    final s = await _serve((r) async {
      await r.drain<void>();
      r.response.statusCode = 200;
      r.response.headers.contentType = ContentType.json;
      r.response.headers.chunkedTransferEncoding = true;
      r.response.write('{"choices":[');
      await r.response.flush(); // then silence
    });
    final h = http.Client();
    addTearDown(() async {
      h.close();
      await s.close(force: true);
    });
    expect(await _failKind(_client(s, h)), AgentErrorKind.network);
  });

  test(
    'a normal fast server still works, also with a slow chunked body',
    () async {
      final s = await _serve((r) async {
        await r.drain<void>();
        r.response.headers.contentType = ContentType.json;
        r.response.headers.chunkedTransferEncoding = true;
        r.response.write(_ok.substring(0, 10));
        await r.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        r.response.write(_ok.substring(10));
        await r.response.close();
      });
      final h = http.Client();
      addTearDown(() async {
        h.close();
        await s.close(force: true);
      });
      expect(await _client(s, h).send(_key, _hist).timeout(_guard), 'fine');
    },
  );

  testWidgets(
    'chat leaves working on a provider that never answers and can send again',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final sec = _MemSecure()..m['agent_api_key_v1'] = _key;
      final store = AgentStore(secure: sec);
      var silent = true;
      final client = AgentClient(
        MockClient((r) async {
          if (silent) return Completer<http.Response>().future;
          return http.Response(
            jsonEncode({
              'content': [
                {'type': 'text', 'text': 'back again'},
              ],
            }),
            200,
          );
        }),
        headersTimeout: _small,
        idleTimeout: _small,
      );
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: AgentChatView(
            client: client,
            store: store,
            tools: ToolRegistry([]),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
      await t.pump(); // Send follows the field: it is enabled by the frame after typing
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pump(const Duration(milliseconds: 100));
      expect(find.byType(AgentTypingPill), findsOneWidget, reason: 'working');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(
        find.byType(AgentTypingPill),
        findsNothing,
        reason: 'left working',
      );
      expect(find.textContaining('Network error'), findsOneWidget);

      silent = false;
      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'again');
      await t.pump(); // Send follows the field: it is enabled by the frame after typing
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      for (var i = 0; i < 10; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('back again'), findsOneWidget);
    },
  );
}
