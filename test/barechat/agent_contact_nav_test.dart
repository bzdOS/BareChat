// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// Agent contact + sync status tile in chat list opens the hub agent view.
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/hub/hub_agent_contact_view.dart';
import 'package:barechat/barechat/agent/ui/agent_list_entry.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  @override
  Future<String?> read(
      {required String key,
      dynamic iOptions,
      dynamic aOptions,
      dynamic lOptions,
      dynamic webOptions,
      dynamic mOptions,
      dynamic wOptions}) async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('chat list shows agent contact tile and opens sync view',
      (tester) async {
    final store = AgentStore(secure: _MemSecure());
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(extensions: const [BCTokens.light]),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: ListView(
          children: [
            AgentListEntry(store: store, hubViewEnabled: true),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('fleet_hub_agent_contact_tile')),
        findsOneWidget);
    expect(find.text(hubAgentContactDemo.syncLabel), findsOneWidget);

    await tester.tap(
        find.byKey(const ValueKey<String>('fleet_hub_agent_contact_tile')));
    await tester.pumpAndSettle();

    expect(find.byType(HubAgentContactView), findsOneWidget);
    expect(find.bySemanticsIdentifier(FleetHubIds.sync), findsOneWidget);
    expect(find.bySemanticsIdentifier(FleetHubIds.agentStep), findsNWidgets(3));
  });
}
