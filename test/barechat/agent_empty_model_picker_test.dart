import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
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
  Future<String?> read({
    required String key,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) async =>
      m[key];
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

Widget _app(Widget home) => MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: home,
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
      'provider without defaultModel: first send opens picker, manual model sends',
      (t) async {
    final sec = _MemSecure()..m['agent_api_key_openrouter_v1'] = 'sk-or-test';
    final store = AgentStore(secure: sec);
    await store.saveSelection(AgentProvider.openrouter, '', null);

    String? seenModel;
    final client = AgentClient(
      fakeCore(MockClient((r) async {
        if (r.method == 'GET') {
          return http.Response('not available', 503);
        }
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        seenModel = body['model'] as String?;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'fake reply'}
              }
            ]
          }),
          200,
        );
      })),
    );

    await t.pumpWidget(_app(AgentChatView(client: client, store: store)));
    await t.pumpAndSettle();

    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
    await t.pump();
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    await t.pumpAndSettle();

    // Picker opened because model was empty; list load failed (503) but manual entry works.
    expect(find.byKey(AgentChatKeys.agentModelManual), findsOneWidget);
    await t.enterText(
        find.byKey(AgentChatKeys.agentModelManual), 'my/manual-model');
    await t.pump();
    await t.tap(find.byKey(AgentChatKeys.agentModelUse));
    await t.pumpAndSettle();

    // After choosing model, message is sent and reply arrives.
    final userText = t.widget<SelectableText>(
      find.descendant(
        of: find.byKey(AgentChatKeys.agentUserMessage),
        matching: find.byType(SelectableText),
      ),
    );
    expect(userText.data, 'hello');
    final replyText = t.widget<SelectableText>(
      find.descendant(
        of: find.byKey(AgentChatKeys.agentReply),
        matching: find.byType(SelectableText),
      ),
    );
    expect(replyText.data, 'fake reply');
    expect(seenModel, 'my/manual-model');
  });
}
