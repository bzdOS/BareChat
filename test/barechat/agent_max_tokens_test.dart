// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The reply limit is a setting the user can see and change: stored, shown in
// the agent settings, applied to the next send, and named in the error that
// says the model ran out of it.
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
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

void main() {
  late List<Map<String, Object?>> events;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AgentLog.reset();
    events = [];
    AgentLog.tap = events.add;
  });
  tearDown(AgentLog.reset);

  group('the store', () {
    test('nothing set: the default', () async {
      expect(await AgentStore(secure: _MemSecure()).loadMaxTokens(), AgentClient.defaultMaxTokens);
    });

    test('what is saved is what is loaded, also in a new store', () async {
      expect(await AgentStore(secure: _MemSecure()).saveMaxTokens(3000), isTrue);
      expect(await AgentStore(secure: _MemSecure()).loadMaxTokens(), 3000);
    });

    test('a value out of range is refused and logged, the last good one stays', () async {
      final s = AgentStore(secure: _MemSecure());
      await s.saveMaxTokens(3000);
      expect(await s.saveMaxTokens(AgentClient.minMaxTokens - 1), isFalse);
      expect(await s.saveMaxTokens(AgentClient.maxMaxTokens + 1), isFalse);
      expect(await s.loadMaxTokens(), 3000);
      expect(events.where((e) => e['ev'] == 'max_tokens_refused'), hasLength(2));
    });

    test('a stored value that is not a usable number is not used, and says so in the log', () async {
      SharedPreferences.setMockInitialValues({AgentStore.maxTokensPref: 5});
      expect(await AgentStore(secure: _MemSecure()).loadMaxTokens(), AgentClient.defaultMaxTokens);
      SharedPreferences.setMockInitialValues({AgentStore.maxTokensPref: 'many'});
      expect(await AgentStore(secure: _MemSecure()).loadMaxTokens(), AgentClient.defaultMaxTokens);
      expect(events.where((e) => e['ev'] == 'max_tokens_unusable'), hasLength(2));
    });

    test('what the settings accept: a whole number in range', () {
      expect(AgentStore.parseMaxTokens(' 4096 '), 4096);
      for (final bad in ['', 'abc', '12.5', '${AgentClient.minMaxTokens - 1}', '${AgentClient.maxMaxTokens + 1}']) {
        expect(AgentStore.parseMaxTokens(bad), isNull, reason: bad);
      }
    });
  });

  group('the agent settings page', () {
    Future<AgentStore> open(WidgetTester t, AgentStore store) async {
      t.view.physicalSize = const Size(800, 3200);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(_app(AgentSettingsPage(
        store: store,
        transport: fakeCore(MockClient((_) async => http.Response('{}', 200))),
      )));
      await t.pumpAndSettle();
      return store;
    }

    String shown(WidgetTester t) =>
        t.widget<TextField>(find.byKey(AgentSettingsKeys.agentMaxTokensField)).controller!.text;

    testWidgets('shows the default, and the stored value after it is set', (t) async {
      await open(t, AgentStore(secure: _MemSecure()));
      expect(shown(t), '${AgentClient.defaultMaxTokens}');
      expect(find.text('Reply limit (tokens)'), findsOneWidget);
      expect(find.textContaining('Raise it if replies come back empty'), findsOneWidget);
    });

    testWidgets('typing a good number saves it', (t) async {
      final store = AgentStore(secure: _MemSecure());
      await open(t, store);
      await t.enterText(find.byKey(AgentSettingsKeys.agentMaxTokensField), '2048');
      await t.pumpAndSettle();
      expect(await store.loadMaxTokens(), 2048);
      expect(find.textContaining('Enter a whole number'), findsNothing);
    });

    testWidgets('a number out of range is flagged and the last good value stays', (t) async {
      final store = AgentStore(secure: _MemSecure());
      await open(t, store);
      await t.enterText(find.byKey(AgentSettingsKeys.agentMaxTokensField), '3000');
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentSettingsKeys.agentMaxTokensField), '10');
      await t.pumpAndSettle();
      expect(find.text('Enter a whole number from ${AgentClient.minMaxTokens} to ${AgentClient.maxMaxTokens}.'), findsOneWidget);
      expect(await store.loadMaxTokens(), 3000);
    });
  });

  group('the chat', () {
    Future<List<Map>> send(WidgetTester t, AgentStore store, List<http.Response> script) async {
      final requests = <Map>[];
      await t.pumpWidget(_app(AgentChatView(
        client: AgentClient(
          fakeCore(MockClient((r) async {
            requests.add(jsonDecode(r.body) as Map);
            return script.removeAt(0);
          })),
          provider: AgentProvider.openCodeGo,
          model: 'm',
        ),
        store: store,
      )));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
      await t.pump();
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 100));
      await t.pumpAndSettle();
      return requests;
    }

    http.Response reply(String content, String finish) => http.Response(
      jsonEncode({
        'choices': [
          {
            'finish_reason': finish,
            'message': {'role': 'assistant', 'content': content},
          },
        ],
      }),
      200,
      headers: {'content-type': 'application/json'},
    );

    AgentStore keyed() {
      final secure = _MemSecure()..m['agent_api_key_opencode_go_v1'] = 'sk-test-fake';
      return AgentStore(secure: secure);
    }

    testWidgets('the limit set in the settings is the limit of the next send', (t) async {
      final store = keyed();
      await store.saveMaxTokens(3000);
      final requests = await send(t, store, [reply('hi', 'stop')]);
      expect(requests.single['max_tokens'], 3000);
    });

    testWidgets('a reply cut off at the limit says so, names the limit and where to change it', (t) async {
      final store = keyed();
      await store.saveMaxTokens(3000);
      await send(t, store, [reply('', 'length')]);
      expect(
        find.textContaining('used the whole reply limit (3000 tokens)'),
        findsOneWidget,
      );
      expect(find.textContaining('agent settings'), findsOneWidget);
      expect(find.text('The agent returned an empty reply.'), findsNothing);
    });
  });
}
