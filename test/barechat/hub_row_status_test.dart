// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/barechat/hub_row_status_test.dart
// purpose: the link state on the chat list's hub line: none, no connection,
//   updated (when), exchanging, a failure that stands with the hub page's word
//   and phrase; all from the status read for the hub page.
// END_AI_HEADER

import 'dart:async';

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/hub/hub_list_row.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_row.dart';
import 'package:barechat/barechat/ui/utils.dart' show formatTimestamp;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../mocks/fake_hub_core.dart';
import 'support/finders.g.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = L10nEn();
  late HubCore saved;
  late FakeHub hub;
  late HubCore core;

  setUp(() {
    saved = HubCore.instance;
    hub = FakeHub();
    core = HubCore.instance = hub.core();
  });
  tearDown(() => HubCore.instance = saved);

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: HubListRow()),
      ),
    );
    await tester.pumpAndSettle();
  }

  void says(WidgetTester tester, String text) =>
      expect(tester.getSemantics(HubOverviewFinders.rowState).label, text);

  testWidgets('a hub not read, or of this device alone, shows no state', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pump(tester);
    expect(HubOverviewFinders.rowState, findsNothing);
    expect(
      hub.calls,
      isEmpty,
      reason: 'drawing the line asks the core nothing',
    );
    hub.state = {'state': 'offline', 'joined': false, 'at': null};
    await core.status();
    await tester.pumpAndSettle();
    expect(HubOverviewFinders.rowState, findsNothing);
    handle.dispose();
  });

  testWidgets('no connection, exchanging, updated with its time', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    hub.state = {'state': 'offline', 'joined': true, 'at': null};
    await core.status();
    await pump(tester);
    says(tester, en.hubOffline);

    final held = Completer<void>();
    hub.holds['barechat_hub_sync'] = held;
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    hub.stateAfterSync = {'state': 'synced', 'joined': true, 'at': at};
    final sync = core.sync();
    await tester.pump();
    await tester.pump();
    says(tester, en.chatListSyncingTooltip);

    held.complete();
    await sync;
    final asked = hub.count('barechat_hub_status');
    await core.status();
    await tester.pumpAndSettle();
    says(
      tester,
      en.hubUpdatedAt(formatTimestamp(at * 1000, const Locale('en'))),
    );
    expect(hub.count('barechat_hub_status'), asked + 1);
    handle.dispose();
  });

  testWidgets('a load, a refusal and a key not taken', (tester) async {
    final handle = tester.ensureSemantics();
    hub.state = {'state': 'joining', 'joined': false, 'at': null};
    await core.status();
    await pump(tester);
    says(tester, en.chatListSyncingTooltip);
    for (final (kind, word, phrase) in [
      ('refused', en.hubStateRefused, en.hubFailRefused),
      ('revoked', en.hubKeyRevoked, en.hubFailRevoked),
    ]) {
      hub.state = {
        'state': 'synced',
        'joined': true,
        'at': 946771200,
        'verdict': {'ok': false, 'kind': kind, 'reason': 'no'},
      };
      await core.status();
      await tester.pumpAndSettle();
      says(tester, word);
      expect(tester.widget<AgentChatRow>(find.byType(AgentChatRow)).preview, phrase);
    }
    hub.state = {
      'state': 'synced',
      'joined': true,
      'at': 946771200,
      'verdict': {'ok': false, 'kind': 'server-key', 'reason': 'no'},
    };
    await core.status();
    await tester.pumpAndSettle();
    says(tester, en.hubOffline);
    expect(
      tester.widget<AgentChatRow>(find.byType(AgentChatRow)).preview,
      en.hubFailServerKey,
    );
    handle.dispose();
  });
}
