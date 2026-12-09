// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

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
import 'agent_fake_core.dart';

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

/// A transport that records the request it was given and answers [reply] (or
/// throws [error]).
class _Rec implements AgentTransport {
  _Rec({this.reply, this.error});
  final Map<String, dynamic>? reply;
  final Object? error;
  final seen = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> send(
    Map<String, dynamic> request, {
    Future<void>? abort,
  }) async {
    seen.add(request);
    if (error != null) throw error!;
    return reply!;
  }
}

AgentClient _client(AgentTransport t, {AgentProvider p = AgentProvider.custom}) =>
    AgentClient(
      t,
      provider: p,
      model: 'm',
      customBase: 'http://127.0.0.1:1/v1',
      headersTimeout: _small,
      idleTimeout: const Duration(milliseconds: 150),
    );

Future<AgentException> _fail(AgentClient c) async {
  try {
    await c.send(_key, _hist).timeout(_guard);
  } on AgentException catch (e) {
    return e;
  }
  fail('expected an AgentException');
}

Map<String, dynamic> _failure(String kind, [int? status]) => {
  'ok': false,
  'status': status,
  'body': null,
  'error_kind': kind,
  'error_detail': 'x',
};

const _ok = {
  'ok': true,
  'status': 200,
  'body': {
    'choices': [
      {
        'message': {'content': 'fine'},
      },
    ],
  },
  'error_kind': null,
  'error_detail': null,
};

// REQ-MISC-035: the waiting itself (headers wait, idle wait between body
// chunks, abort) is done by the core and proved against a real socket in
// native/barechat_core/src/tests_agent_http.rs. Here: what the client asks of
// the core and how it reads the core's answer.
void main() {
  test('the request carries both timeouts of the client, in milliseconds', () async {
    final t = _Rec(reply: _ok);
    expect(await _client(t).send(_key, _hist), 'fine');
    expect(t.seen, hasLength(1));
    expect(t.seen.single['headers_timeout_ms'], 300);
    expect(t.seen.single['idle_timeout_ms'], 150);
    expect(t.seen.single['method'], 'POST');
    expect(t.seen.single['url'], 'http://127.0.0.1:1/v1/chat/completions');
    expect(t.seen.single['no_subscription_on_403'], isFalse);
  });

  test('default timeouts are the long headers wait and the shorter idle wait', () async {
    final t = _Rec(reply: _ok);
    await AgentClient(t, provider: AgentProvider.custom, model: 'm', customBase: 'http://127.0.0.1:1/v1').send(_key, _hist);
    expect(t.seen.single['headers_timeout_ms'], 180000);
    expect(t.seen.single['idle_timeout_ms'], 60000);
  });

  test('only OpenCode Go asks for 403 to mean no subscription', () async {
    final t = _Rec(reply: _ok);
    await _client(t, p: AgentProvider.openCodeGo).send(_key, _hist);
    expect(t.seen.single['no_subscription_on_403'], isTrue);
  });

  test('timeout, aborted and network from the core are all a network error', () async {
    for (final kind in ['timeout', 'aborted', 'network']) {
      final e = await _fail(_client(_Rec(reply: _failure(kind))));
      expect(e.kind, AgentErrorKind.network, reason: kind);
      expect(e.toString(), isNot(contains(_key)));
    }
  });

  test('a transport that throws is a network error', () async {
    final e = await _fail(_client(_Rec(error: StateError(_key))));
    expect(e.kind, AgentErrorKind.network);
    expect(e.toString(), isNot(contains(_key)));
  });

  test('bad_key, no_subscription and http keep their status', () async {
    expect(
      (await _fail(_client(_Rec(reply: _failure('bad_key', 401))))).kind,
      AgentErrorKind.badKey,
    );
    final go = await _fail(_client(_Rec(reply: _failure('no_subscription', 403))));
    expect((go.kind, go.status), (AgentErrorKind.noSubscription, 403));
    final h = await _fail(_client(_Rec(reply: _failure('http', 502))));
    expect((h.kind, h.status), (AgentErrorKind.http, 502));
  });

  test('an ok answer whose body is not a JSON object is an empty reply', () async {
    final e = await _fail(
      _client(_Rec(reply: {'ok': true, 'status': 200, 'body': null})),
    );
    expect(e.kind, AgentErrorKind.emptyReply);
  });

  testWidgets(
    'chat leaves working on a provider that never answers and can send again',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final sec = _MemSecure()..m['agent_api_key_v1'] = _key;
      final store = AgentStore(secure: sec);
      var silent = true;
      final client = AgentClient(
        fakeCore(MockClient((r) async {
          if (silent) return Completer<http.Response>().future;
          return http.Response(
            jsonEncode({
              'content': [
                {'type': 'text', 'text': 'back again'},
              ],
            }),
            200,
          );
        })),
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
