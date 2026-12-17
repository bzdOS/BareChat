// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Agent contact + sync status view (design 0.9): presentational plugin-view
// surface for the rfw renderer. No hub rooms, no backend call.
import 'package:barechat/barechat/agent/hub/hub_agent_contact_view.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Widget themed(Brightness brightness, Widget child) {
    final palette = brightness == Brightness.dark ? BCTokens.dark : BCTokens.light;
    return MaterialApp(
      theme: ThemeData(brightness: brightness, extensions: [palette]),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: child,
    );
  }

  Future<void> pump(WidgetTester tester, Brightness brightness, {bool online = false, VoidCallback? onHubTask}) async {
    tester.view.physicalSize = const Size(430, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = HubAgentContactData(
      name: hubAgentContactDemo.name,
      title: hubAgentContactDemo.title,
      status: hubAgentContactDemo.status,
      stepsTitle: hubAgentContactDemo.stepsTitle,
      hubButtonLabel: hubAgentContactDemo.hubButtonLabel,
      online: online,
      syncLabel: online ? 'синхронизировано' : hubAgentContactDemo.syncLabel,
      steps: hubAgentContactDemo.steps,
    );
    await tester.pumpWidget(themed(brightness, HubAgentContactView(data: data, onHubTask: onHubTask)));
    await tester.pumpAndSettle();
  }

  for (final brightness in [Brightness.light, Brightness.dark]) {
    final tag = brightness == Brightness.dark ? 'dark' : 'light';

    testWidgets('agent contact view renders ($tag)', (tester) async {
      var taps = 0;
      await pump(tester, brightness, onHubTask: () => taps++);

      expect(find.bySemanticsIdentifier(FleetHubIds.agentContact), findsOneWidget);
      expect(find.bySemanticsIdentifier(FleetHubIds.agentStep), findsNWidgets(3));
      expect(find.bySemanticsIdentifier(FleetHubIds.hubTaskButton), findsOneWidget);
      expect(find.bySemanticsIdentifier(FleetHubIds.sync), findsOneWidget);
      expect(find.text('задача в хаб'), findsOneWidget);
      expect(find.text('не подключено · показан последний снимок'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('fleet_hub_task_button')));
      await tester.pump();
      expect(taps, 1);
    });
  }

  testWidgets('sync status shows online label honestly', (tester) async {
    await pump(tester, Brightness.light, online: true);
    expect(find.text('синхронизировано'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget);
  });
}
