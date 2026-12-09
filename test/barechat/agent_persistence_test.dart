// REQ-MISC-038 (per-chat provider/model choice) and REQ-MISC-039 (a refused
// key or selection write is shown, never swallowed).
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

const _secret = 'sk-secret-NEVER-PRINT-1234567890';

class _Sec extends FlutterSecureStorage {
  _Sec();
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

/// write throws, like a keychain that refuses (macOS without entitlement).
class _Throwing extends _Sec {
  @override
  Future<void> write({required String key, required String? value, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    throw Exception('keychain refused');
  }
}

/// write returns normally and stores nothing.
class _Silent extends _Sec {
  @override
  Future<void> write({required String key, required String? value, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {}
}

class _RefusingPrefs extends AgentStore {
  _RefusingPrefs(FlutterSecureStorage s) : super(secure: s);
  @override
  Future<bool> saveChatSelection(String id, AgentProvider p, String? m, String? b) async => false;
}

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: home,
);

/// Visible Text widgets only: the obscured input field legitimately holds what the user typed.
Finder _textWith(String s) =>
    find.byWidgetPredicate((w) => w is Text && (w.data ?? '').contains(s));

const _saveFailed = 'The key could not be saved';

Future<void> _saveAnthropic(WidgetTester t, AgentStore store) async {
  await t.binding.setSurfaceSize(const Size(800, 4000));
  addTearDown(() => t.binding.setSurfaceSize(null));
  await t.pumpWidget(_app(AgentSettingsPage(store: store)));
  await t.pumpAndSettle();
  await t.tap(find.byKey(AgentSettingsKeys.agentProviderRow('anthropic')));
  await t.pumpAndSettle();
  await t.enterText(find.byKey(AgentSettingsKeys.agentKeyInput('anthropic')), _secret);
  await t.tap(find.byKey(AgentSettingsKeys.agentKeySave('anthropic')));
  await t.pumpAndSettle();
}

http.Client _models(Map<String, List<String>> byHost, {bool fail = false}) =>
    MockClient((r) async {
      if (fail) return http.Response('boom', 500);
      final ids = byHost[r.url.host] ?? const <String>[];
      return http.Response(
        jsonEncode({'data': [for (final i in ids) {'id': i}]}),
        200,
      );
    });

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('key save is never lost silently', () {
    test('saveKey: false on a throwing write and on a write that stores nothing, true otherwise', () async {
      expect(await AgentStore(secure: _Throwing()).saveKey(_secret), isFalse);
      expect(await AgentStore(secure: _Silent()).saveKey(_secret), isFalse);
      final ok = _Sec();
      expect(await AgentStore(secure: ok).saveKey(' $_secret '), isTrue);
      expect(ok.m['agent_api_key_v1'], _secret);
    });

    testWidgets('throwing write: error shown, no key echoed, nothing masked', (t) async {
      await _saveAnthropic(t, AgentStore(secure: _Throwing()));
      expect(find.textContaining(_saveFailed), findsOneWidget);
      expect(_textWith('NEVER-PRINT'), findsNothing);
      expect(find.text('No key saved'), findsNWidgets(AgentProvider.values.length));
    });

    testWidgets('silently dropped write: error shown, not "saved"', (t) async {
      await _saveAnthropic(t, AgentStore(secure: _Silent()));
      expect(find.textContaining(_saveFailed), findsOneWidget);
      expect(_textWith('7890'), findsNothing);
      expect(find.text('No key saved'), findsNWidgets(AgentProvider.values.length));
    });

    testWidgets('normal write: no error, key readable, only masked on screen', (t) async {
      final sec = _Sec();
      final store = AgentStore(secure: sec);
      await _saveAnthropic(t, store);
      expect(find.textContaining(_saveFailed), findsNothing);
      expect(await store.readKey(AgentProvider.anthropic), _secret);
      expect(find.textContaining('7890'), findsOneWidget);
      expect(_textWith('NEVER-PRINT'), findsNothing);
    });
  });

  group('provider and model chosen in the chat, per chat', () {
    Future<void> pump(WidgetTester t, AgentStore store, http.Client c, {String? conversationId}) async {
      await t.pumpWidget(_app(AgentChatView(
        client: AgentClient(fakeCore(c)),
        store: store,
        conversationId: conversationId,
        tools: ToolRegistry([]),
      )));
      await t.pumpAndSettle();
    }

    final models = {
      'openrouter.ai': ['or-model-a', 'or-model-b'],
      'api.z.ai': ['glm-4.6'],
    };

    testWidgets('header switches provider and model; survives restart; other chat has its own', (t) async {
      final sec = _Sec()
        ..m['agent_api_key_v1'] = 'sk-ant-aaaaaaaa1111'
        ..m['agent_api_key_openrouter_v1'] = 'sk-or-bbbbbbbb2222';
      final store = AgentStore(secure: sec);
      final http_ = _models(models);
      // A conversation that exists already (a chat is reopened by its id).
      final chat = AgentStore.newId();
      final session = AgentStore.newId();
      await store.saveConversation(chat, session, [const AgentMessage('user', 'hi'), const AgentMessage('assistant', 'hello')]);
      await pump(t, store, http_, conversationId: chat);
      expect(find.text('Anthropic · claude-sonnet-5-5'), findsOneWidget);

      await t.tap(find.byKey(AgentChatKeys.agentModelChip));
      await t.pumpAndSettle();
      // Provider without a key is marked, and it is selectable.
      await t.tap(find.byKey(const ValueKey('agent_chat_provider_select')));
      await t.pumpAndSettle();
      expect(find.text('Z.ai (no key)'), findsOneWidget);
      expect(find.text('OpenRouter'), findsWidgets);
      await t.tap(find.text('OpenRouter').last);
      await t.pumpAndSettle();
      // The picker reopened for OpenRouter and loaded its models.
      await t.tap(find.byKey(AgentChatKeys.agentModelOption('or-model-b')));
      await t.pumpAndSettle();
      expect(find.text('OpenRouter · or-model-b'), findsOneWidget);

      final saved = await store.loadChatSelection(session);
      expect(saved.provider, AgentProvider.openrouter);
      expect(saved.model, 'or-model-b');
      // The global default (settings) was not touched by the chat.
      expect((await store.loadSelection()).provider, isNull);

      // Restart on the same SharedPreferences: new widget, new client.
      await t.pumpWidget(_app(const SizedBox()));
      await pump(t, AgentStore(secure: sec), http_, conversationId: chat);
      expect(find.text('OpenRouter · or-model-b'), findsOneWidget);

      // A new chat has its own (default) choice...
      await t.pumpWidget(_app(const SizedBox()));
      await pump(t, AgentStore(secure: sec), http_);
      expect(find.text('Anthropic · claude-sonnet-5-5'), findsOneWidget);
      // ...and the first conversation keeps its choice.
      expect((await store.loadChatSelection(session)).model, 'or-model-b');
    });

    testWidgets('a global choice saved before per-chat selection is the default of a chat without one', (t) async {
      final sec = _Sec()..m['agent_api_key_zai_v1'] = 'zk-1234567890';
      final store = AgentStore(secure: sec);
      await store.saveSelection(AgentProvider.zai, 'glm-4.5', null);
      await pump(t, store, _models(models));
      expect(find.text('Z.ai · glm-4.5'), findsOneWidget);
    });

    testWidgets('no key: menu still opens with manual entry and the reason', (t) async {
      final store = AgentStore(secure: _Sec());
      await store.saveSelection(AgentProvider.zai, null, null);
      await pump(t, store, _models(models));
      await t.tap(find.byKey(AgentChatKeys.agentModelChip));
      await t.pumpAndSettle();
      expect(find.text('Save a key first to load the model list.'), findsOneWidget);
      expect(find.byKey(AgentChatKeys.agentModelManual), findsOneWidget);
      await t.enterText(find.byKey(AgentChatKeys.agentModelManual), 'my-model');
      await t.pump();
      await t.tap(find.byKey(AgentChatKeys.agentModelUse));
      await t.pumpAndSettle();
      expect(find.text('Z.ai · my-model'), findsOneWidget);
    });

    testWidgets('model list call fails: menu opens with manual entry and the failure caption', (t) async {
      final sec = _Sec()..m['agent_api_key_zai_v1'] = 'zk-1234567890';
      final store = AgentStore(secure: sec);
      await store.saveSelection(AgentProvider.zai, null, null);
      await pump(t, store, _models(models, fail: true));
      await t.tap(find.byKey(AgentChatKeys.agentModelChip));
      await t.pumpAndSettle();
      expect(
        find.text('Could not load the model list. Type the model name instead.'),
        findsOneWidget,
      );
      expect(find.byKey(AgentChatKeys.agentModelManual), findsOneWidget);
    });

    testWidgets('refused selection write shows an error', (t) async {
      final sec = _Sec()..m['agent_api_key_zai_v1'] = 'zk-1234567890';
      final store = _RefusingPrefs(sec);
      await store.saveSelection(AgentProvider.zai, null, null);
      await pump(t, store, _models(models));
      await t.tap(find.byKey(AgentChatKeys.agentModelChip));
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentChatKeys.agentModelOption('glm-4.6')));
      await t.pumpAndSettle();
      expect(find.textContaining('could not be saved and will be lost'), findsOneWidget);
    });
  });
}
