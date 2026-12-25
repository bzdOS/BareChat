import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_list_entry.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatKeys, AgentListEntryKeys, AgentSettingsKeys;
import 'agent_fake_core.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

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
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('no key: entry is visible with a prompt and opens key page', (
    t,
  ) async {
    final store = AgentStore(secure: _MemSecure());
    await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
    await t.pumpAndSettle();
    expect(find.byKey(AgentListEntryKeys.agentListEntry), findsNothing);
    expect(find.byKey(AgentListEntryKeys.agentListEntrySetup), findsOneWidget);
    expect(find.text('AI agent'), findsOneWidget);
    expect(find.text('Add an API key to chat with the agent'), findsOneWidget);
    expect(findGlyph(BCIcons.bot), findsOneWidget);

    await t.tap(find.byKey(AgentListEntryKeys.agentListEntrySetup));
    await t.pumpAndSettle();
    expect(find.byType(AgentSettingsPage), findsOneWidget);
    expect(find.byType(AgentChatView), findsNothing);
  });

  testWidgets('with key: entry opens the chat, not the key page', (t) async {
    final sec = _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake';
    final store = AgentStore(secure: sec);
    await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
    await t.pumpAndSettle();
    expect(find.byKey(AgentListEntryKeys.agentListEntrySetup), findsNothing);
    expect(find.text('Add an API key to chat with the agent'), findsNothing);
    await t.tap(find.byKey(AgentListEntryKeys.agentListEntry));
    await t.pumpAndSettle();
    expect(find.byType(AgentChatView), findsOneWidget);
    expect(find.byType(AgentSettingsPage), findsNothing);
  });

  testWidgets('key: entry appears, chat shows fake reply, key stays masked', (
    t,
  ) async {
    final sec = _MemSecure();
    final store = AgentStore(secure: sec);
    await t.pumpWidget(_app(AgentSettingsPage(store: store)));
    await t.pumpAndSettle();
    await t.tap(find.byKey(AgentSettingsKeys.agentProviderRow('anthropic')));
    await t.pumpAndSettle();
    await t.enterText(
      find.byKey(AgentSettingsKeys.agentKeyInput('anthropic')),
      'sk-test-fake-1234567890',
    );
    await t.tap(find.byKey(AgentSettingsKeys.agentKeySave('anthropic')));
    await t.pumpAndSettle();
    expect(find.textContaining('test-fake'), findsNothing);
    expect(find.textContaining('7890'), findsOneWidget);

    await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
    await t.pumpAndSettle();
    expect(find.byKey(AgentListEntryKeys.agentListEntry), findsOneWidget);
    expect(find.byKey(AgentListEntryKeys.agentListEntrySetup), findsNothing);
  });

  testWidgets('sending shows the fake reply; errors render as text', (t) async {
    final sec = _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake';
    final store = AgentStore(secure: sec);
    var status = 200;
    final client = AgentClient(
      fakeCore(MockClient(
        (r) async => http.Response(
          jsonEncode({
            'content': [
              {'type': 'text', 'text': 'fake reply'},
            ],
          }),
          status,
        ),
      )),
    );
    await t.pumpWidget(_app(AgentChatView(client: client, store: store)));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
    await t.pump(); // Send follows the field: it is enabled by the frame after typing
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    await t.pumpAndSettle();
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('fake reply'), findsOneWidget);
    final saved = (await store.loadConversations()).single;
    expect((await store.loadConversationHistory(saved.id)).length, 2);
    expect(saved.title, 'hello', reason: 'the row is titled by the first thing said');
    expect(saved.preview, 'fake reply');

    status = 401;
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'again');
    await t.pump(); // Send follows the field: it is enabled by the frame after typing
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    await t.pumpAndSettle();
    expect(find.textContaining('API key was rejected'), findsOneWidget);
  });

  Future<void> openRow(WidgetTester t, String id) async {
    final row = find.byKey(AgentSettingsKeys.agentProviderRow(id));
    await t.ensureVisible(row);
    await t.tap(row);
    await t.pumpAndSettle();
  }

  Future<void> saveKeyIn(WidgetTester t, String id, String key) async {
    await openRow(t, id);
    final input = find.byKey(AgentSettingsKeys.agentKeyInput(id));
    await t.ensureVisible(input);
    await t.enterText(input, key);
    final save = find.byKey(AgentSettingsKeys.agentKeySave(id));
    await t.ensureVisible(save);
    await t.tap(save);
    await t.pumpAndSettle();
  }

  group('per-provider keys', () {
    testWidgets('every provider has a row; two saved keys show masks at once', (t) async {
      final sec = _MemSecure()
        ..m['agent_api_key_v1'] = 'sk-ant-aaaaaaaa1111'
        ..m['agent_api_key_openrouter_v1'] = 'sk-or-bbbbbbbb2222';
      await t.binding.setSurfaceSize(const Size(800, 4000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_app(AgentSettingsPage(store: AgentStore(secure: sec))));
      await t.pumpAndSettle();
      for (final p in AgentProvider.values) {
        expect(find.byKey(AgentSettingsKeys.agentProviderRow(p.id)), findsOneWidget);
      }
      expect(
        (t.widget(find.byKey(AgentSettingsKeys.agentKeyMasked('anthropic'))) as Text).data,
        AgentStore.mask('sk-ant-aaaaaaaa1111'),
      );
      expect(
        (t.widget(find.byKey(AgentSettingsKeys.agentKeyMasked('openrouter'))) as Text).data,
        AgentStore.mask('sk-or-bbbbbbbb2222'),
      );
      expect(find.text('No key saved'), findsNWidgets(AgentProvider.values.length - 2));
      expect(find.textContaining('aaaaaaaa'), findsNothing);
      expect(find.textContaining('bbbbbbbb'), findsNothing);
    });

    testWidgets('saving one provider key leaves the other untouched', (t) async {
      final sec = _MemSecure()..m['agent_api_key_v1'] = 'sk-ant-aaaaaaaa1111';
      await t.binding.setSurfaceSize(const Size(800, 4000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_app(AgentSettingsPage(store: AgentStore(secure: sec))));
      await t.pumpAndSettle();
      await saveKeyIn(t, 'openrouter', 'sk-or-bbbbbbbb2222');
      expect(sec.m['agent_api_key_openrouter_v1'], 'sk-or-bbbbbbbb2222');
      expect(sec.m['agent_api_key_v1'], 'sk-ant-aaaaaaaa1111');
      expect(sec.m.length, 2);
    });

    testWidgets('first saved key makes its provider active when the active one has none', (t) async {
      final sec = _MemSecure();
      final store = AgentStore(secure: sec);
      await t.binding.setSurfaceSize(const Size(800, 4000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_app(AgentSettingsPage(store: store)));
      await t.pumpAndSettle();
      expect(find.byKey(AgentSettingsKeys.agentProviderActive('anthropic')), findsOneWidget);
      await saveKeyIn(t, 'openrouter', 'sk-or-bbbbbbbb2222');
      expect((await store.loadSelection()).provider, AgentProvider.openrouter);
      expect(find.byKey(AgentSettingsKeys.agentProviderActive('openrouter')), findsOneWidget);
      expect(find.byKey(AgentSettingsKeys.agentProviderActive('anthropic')), findsNothing);
      // A second key must not steal the active slot.
      await saveKeyIn(t, 'anthropic', 'sk-ant-aaaaaaaa1111');
      expect((await store.loadSelection()).provider, AgentProvider.openrouter);
    });

    testWidgets('removing the active provider key does not switch provider', (t) async {
      final sec = _MemSecure()
        ..m['agent_api_key_v1'] = 'sk-ant-aaaaaaaa1111'
        ..m['agent_api_key_openrouter_v1'] = 'sk-or-bbbbbbbb2222';
      final store = AgentStore(secure: sec);
      await store.saveSelection(AgentProvider.openrouter, 'm', null);
      await t.binding.setSurfaceSize(const Size(800, 4000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_app(AgentSettingsPage(store: store)));
      await t.pumpAndSettle();
      await openRow(t, 'openrouter');
      final rm = find.byKey(AgentSettingsKeys.agentKeyRemove('openrouter'));
      await t.ensureVisible(rm);
      await t.tap(rm);
      await t.pumpAndSettle();
      expect(sec.m.containsKey('agent_api_key_openrouter_v1'), isFalse);
      expect(sec.m['agent_api_key_v1'], 'sk-ant-aaaaaaaa1111');
      expect((await store.loadSelection()).provider, AgentProvider.openrouter);
      expect(find.byKey(AgentSettingsKeys.agentProviderActive('openrouter')), findsOneWidget);
    });

    testWidgets('list entry: key only on a non-active provider still prompts', (t) async {
      final sec = _MemSecure()..m['agent_api_key_openrouter_v1'] = 'sk-or-bbbbbbbb2222';
      final store = AgentStore(secure: sec);
      await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
      await t.pumpAndSettle();
      expect(find.byKey(AgentListEntryKeys.agentListEntrySetup), findsOneWidget);
      expect(find.byKey(AgentListEntryKeys.agentListEntry), findsNothing);

      await store.saveSelection(AgentProvider.openrouter, null, null);
      await t.pumpAndSettle();
      expect(find.byKey(AgentListEntryKeys.agentListEntry), findsOneWidget);
      expect(find.byKey(AgentListEntryKeys.agentListEntrySetup), findsNothing);
    });
  });
}
