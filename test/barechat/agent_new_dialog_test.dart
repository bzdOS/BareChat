// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// A new dialog with no model chosen: it opens, says so, offers the choice, and
// a model list that does not come neither hides the choice nor loses the text.
import 'dart:async';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentChatKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_fake_core.dart';

const _base = 'https://models.example.org/v1';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  for (final provider in [AgentProvider.openrouter, AgentProvider.custom]) {
    testWidgets(
      '${provider.id}: the choice opens at once while the list is still on its way',
      (t) async {
        final store = AgentStore(secure: const FlutterSecureStorage());
        await store.saveKey('sk-test-fake', provider, _base);
        await store.saveSelection(provider, '', _base);
        final answer = Completer<http.Response>();
        final client = AgentClient(
          fakeCore(MockClient((r) => answer.future)),
        );
        await t.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: AgentChatView(client: client, store: store),
          ),
        );
        await t.pumpAndSettle();
        expect(find.byKey(AgentChatKeys.agentNoModel), findsOneWidget);
        await t.enterText(find.byKey(AgentChatKeys.agentInput), 'kept words');

        await t.tap(find.byKey(AgentChatKeys.agentChooseModel));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(find.byKey(AgentChatKeys.agentModelManual), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);

        // Dismissed: the dialog with the agent stays, and so does the text.
        await t.tapAt(const Offset(5, 5));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(find.byKey(AgentChatKeys.agentModelManual), findsNothing);
        expect(find.byType(AgentChatView), findsOneWidget);
        expect(find.byKey(AgentChatKeys.agentNoModel), findsOneWidget);
        expect(
          t.widget<EditableText>(find.byType(EditableText)).controller.text,
          'kept words',
        );

        // The list that arrives after the dialog is gone changes nothing.
        answer.complete(http.Response('{"data":[]}', 200));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('a list that does not come says why and can be asked again', (
    t,
  ) async {
    final store = AgentStore(secure: const FlutterSecureStorage());
    await store.saveKey('sk-test-fake', AgentProvider.openrouter);
    await store.saveSelection(AgentProvider.openrouter, '', null);
    var asked = 0;
    final client = AgentClient(
      fakeCore(
        MockClient((r) async {
          if (asked++ == 0) return http.Response('no', 500);
          return http.Response('{"data":[{"id":"vendor/listed-model"}]}', 200);
        }),
      ),
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: AgentChatView(client: client, store: store),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(AgentChatKeys.agentModelChip));
    await t.pumpAndSettle();
    expect(
      t.widget<Text>(find.byKey(AgentChatKeys.agentModelFailedWhy)).data,
      contains('HTTP 500'),
    );
    await t.tap(find.byKey(AgentChatKeys.agentModelRetry));
    await t.pumpAndSettle();
    expect(find.byKey(AgentChatKeys.agentModelFailed), findsNothing);
    expect(
      find.byKey(AgentChatKeys.agentModelOption('vendor/listed-model')),
      findsOneWidget,
    );
  });
}
