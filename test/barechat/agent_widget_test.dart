import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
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

  testWidgets('no key: no agent entry', (t) async {
    final store = AgentStore(secure: _MemSecure());
    await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
    await t.pumpAndSettle();
    expect(find.byKey(AgentListEntryKeys.agentListEntry), findsNothing);
  });

  testWidgets('key: entry appears, chat shows fake reply, key stays masked', (
    t,
  ) async {
    final sec = _MemSecure();
    final store = AgentStore(secure: sec);
    await t.pumpWidget(_app(AgentSettingsPage(store: store)));
    await t.pumpAndSettle();
    await t.enterText(
      find.byKey(AgentSettingsKeys.agentKeyInput),
      'sk-test-fake-1234567890',
    );
    await t.tap(find.byKey(AgentSettingsKeys.agentKeySave));
    await t.pumpAndSettle();
    expect(find.textContaining('test-fake'), findsNothing);
    expect(find.textContaining('7890'), findsOneWidget);

    await t.pumpWidget(_app(Scaffold(body: AgentListEntry(store: store))));
    await t.pumpAndSettle();
    expect(find.byKey(AgentListEntryKeys.agentListEntry), findsOneWidget);
  });

  testWidgets('sending shows the fake reply; errors render as text', (t) async {
    final sec = _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake';
    final store = AgentStore(secure: sec);
    var status = 200;
    final client = AgentClient(
      MockClient(
        (r) async => http.Response(
          jsonEncode({
            'content': [
              {'type': 'text', 'text': 'fake reply'},
            ],
          }),
          status,
        ),
      ),
    );
    await t.pumpWidget(_app(AgentChatView(client: client, store: store)));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    await t.pumpAndSettle();
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('fake reply'), findsOneWidget);
    expect((await store.loadHistory()).length, 2);

    status = 401;
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'again');
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    await t.pumpAndSettle();
    expect(find.textContaining('API key was rejected'), findsOneWidget);
  });
}
