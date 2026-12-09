import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_feature.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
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
}

class _HubTool extends AgentTool {
  @override
  String get name => 'hub_task_add';
  @override
  String get description => '';
  @override
  Map<String, dynamic> get inputSchema => const {};
  @override
  Future<String> run(Map<String, dynamic> args) async => '{}';
}

const _overview = ValueKey('agent_hub_overview');

/// [hubView] null: use the widget default (the compile-time switch).
Future<void> _open(WidgetTester t, {bool? hubView}) async {
  final client = AgentClient(fakeCore(MockClient((_) async => http.Response('{}', 200))));
  final store = AgentStore(secure: _MemSecure());
  Future<List<AgentTool>> hub() async => [_HubTool()];
  await t.pumpWidget(MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: hubView == null
        ? AgentChatView(client: client, store: store, extraTools: hub)
        : AgentChatView(client: client, store: store, extraTools: hub, hubViewEnabled: hubView),
  ));
  await t.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the hub view switch is off unless built with BARECHAT_HUB_VIEW=true', () {
    expect(kHubViewEnabled, isFalse);
  });

  testWidgets('default: hub tools loaded, yet the hub overview button is absent', (t) async {
    await _open(t);
    expect(find.byKey(_overview), findsNothing);
    expect(find.byIcon(Icons.hub_outlined), findsNothing);
  });

  testWidgets('hubViewEnabled: true shows the button', (t) async {
    await _open(t, hubView: true);
    expect(find.byKey(_overview), findsOneWidget);
  });

  testWidgets('hubViewEnabled: false hides the button', (t) async {
    await _open(t, hubView: false);
    expect(find.byKey(_overview), findsNothing);
  });
}
