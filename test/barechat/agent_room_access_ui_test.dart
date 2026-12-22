// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// What the user sees of the agent's reading of chats: the card that asks before
// the agent reads a room, and the list in the agent settings where the user
// takes a yes back.
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/domain/room_access.dart';
import 'package:barechat/barechat/agent/domain/room_tools.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentChatIds, AgentChatKeys, AgentSettingsIds, AgentSettingsKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_fake_core.dart';

const _family = '!family:x';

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

/// purpose: the schema id [id] has its own semantics node, not one merged into
///   the card, dialog or row around it: automation and screen readers act on
///   the node, so a swallowed button cannot be pressed on its own.
void _ownNode(String id) => expect(
  find.semantics.byPredicate(
    (n) => !n.isMergedIntoParent && n.getSemanticsData().identifier == id,
  ),
  findsOne,
  reason: id,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the card that asks before reading', () {
    late AgentRoomAccess access;
    late List<String> reads;
    late List<Map> requests;

    http.Response toolUse() => http.Response(
      jsonEncode({
        'stop_reason': 'tool_use',
        'content': [
          {'type': 'tool_use', 'id': 't1', 'name': 'read_room', 'input': {'room_id': _family}},
        ],
      }),
      200,
    );
    http.Response text(String t) => http.Response(
      jsonEncode({
        'content': [
          {'type': 'text', 'text': t},
        ],
      }),
      200,
    );

    Future<void> ask(WidgetTester t) async {
      access = AgentRoomAccess();
      reads = [];
      requests = [];
      var n = 0;
      final store = AgentStore(secure: _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake');
      await t.pumpWidget(_app(
        AgentChatView(
          client: AgentClient(fakeCore(MockClient((r) async {
            requests.add(jsonDecode(r.body) as Map);
            return n++ == 0 ? toolUse() : text('answered');
          }))),
          store: store,
          tools: ToolRegistry([
            ReadRoomTool(
              read: (id, {before, required limit}) async {
                reads.add(id);
                return RoomPage([ChatLine('e1', 'Anna', 1000, 'dinner at 7?')]);
              },
              roomName: (id) => id == _family ? 'Family' : null,
              access: access,
            ),
          ]),
        ),
      ));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(AgentChatKeys.agentInput), 'what did Anna say?');
      await t.pump();
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      // Not pumpAndSettle: while the agent waits for the answer the typing
      // indicator animates for ever.
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 100));
    }

    // A test that leaves the question open leaves the agent waiting for ever.
    Future<void> decline(WidgetTester t) async {
      await t.tap(find.byKey(AgentChatKeys.agentConfirmDecline));
      await t.pumpAndSettle();
    }

    testWidgets('the card names the chat, says where the messages go, and offers Allow reading', (t) async {
      await ask(t);
      expect(find.byKey(AgentChatKeys.agentConfirmCard), findsOneWidget);
      expect(find.text('Let the agent read this chat?'), findsOneWidget);
      expect(find.text('Chat: Family'), findsOneWidget);
      expect(find.textContaining('model provider'), findsOneWidget);
      expect(find.text('Allow reading'), findsOneWidget);
      expect(find.text('Send'), findsNothing, reason: 'it is not a message to send');
      expect(reads, isEmpty, reason: 'nothing is read before the yes');
      await decline(t);
    });

    testWidgets('the card and each of its buttons are separate semantics nodes', (t) async {
      final handle = t.ensureSemantics();
      await ask(t);
      _ownNode(AgentChatIds.agentConfirmCard);
      _ownNode(AgentChatIds.agentConfirmText);
      _ownNode(AgentChatIds.agentConfirmDecline);
      _ownNode(AgentChatIds.agentConfirmSend);
      await decline(t);
      handle.dispose();
    });

    testWidgets('Allow reading: the room is read, remembered, and the answer comes', (t) async {
      await ask(t);
      await t.tap(find.byKey(AgentChatKeys.agentConfirmSend));
      await t.pumpAndSettle();
      expect(find.byKey(AgentChatKeys.agentConfirmCard), findsNothing);
      expect(reads, [_family]);
      expect(await access.allows(_family), isTrue);
      expect(find.text('answered'), findsOneWidget);
    });

    testWidgets('Decline: nothing is read or remembered, the model is told, the chat goes on', (t) async {
      await ask(t);
      await t.tap(find.byKey(AgentChatKeys.agentConfirmDecline));
      await t.pumpAndSettle();
      expect(find.byKey(AgentChatKeys.agentConfirmCard), findsNothing);
      expect(reads, isEmpty);
      expect(await access.allows(_family), isFalse);
      expect(jsonEncode(requests.last), contains('do not ask again'));
      expect(find.text('answered'), findsOneWidget);
    });
  });

  group('the list in the agent settings', () {
    Future<AgentRoomAccess> open(WidgetTester t, {List<String> allowed = const []}) async {
      final access = AgentRoomAccess();
      for (final id in allowed) {
        await access.allow(id);
      }
      // A page tall enough to build every row: a ListView builds what is near.
      t.view.physicalSize = const Size(800, 3200);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final store = AgentStore(secure: _MemSecure());
      await t.pumpWidget(_app(AgentSettingsPage(
        store: store,
        transport: fakeCore(MockClient((_) async => http.Response('{}', 200))),
        access: access,
        roomName: (id) => {_family: 'Family'}[id],
      )));
      await t.pumpAndSettle();
      return access;
    }

    testWidgets('nothing opened yet: says so', (t) async {
      await open(t);
      expect(find.byKey(AgentSettingsKeys.agentAccessEmpty), findsOneWidget);
      expect(find.textContaining('asks the first time'), findsOneWidget);
    });

    testWidgets('an opened chat is listed by name and taking it back closes it', (t) async {
      final access = await open(t, allowed: [_family, '!gone:x']);
      expect(find.byKey(AgentSettingsKeys.agentAccessEmpty), findsNothing);
      expect(find.text('Family'), findsOneWidget);
      expect(find.text('!gone:x'), findsOneWidget, reason: 'a chat that is not in the list shows its id, still revocable');
      await t.tap(find.byKey(AgentSettingsKeys.agentAccessRevoke(_family)));
      await t.pumpAndSettle();
      expect(find.text('Family'), findsNothing);
      expect(find.text('!gone:x'), findsOneWidget);
      expect(await access.allows(_family), isFalse);
      await t.tap(find.byKey(AgentSettingsKeys.agentAccessRevoke('!gone:x')));
      await t.pumpAndSettle();
      expect(find.byKey(AgentSettingsKeys.agentAccessEmpty), findsOneWidget);
    });

    testWidgets('the chat row and its revoke button are separate semantics nodes', (t) async {
      final handle = t.ensureSemantics();
      await open(t, allowed: [_family]);
      _ownNode(AgentSettingsIds.agentAccessRoom);
      _ownNode(AgentSettingsIds.agentAccessRevoke);
      handle.dispose();
    });

    testWidgets('the revoke button says which chat it takes back', (t) async {
      await open(t, allowed: [_family]);
      expect(find.byTooltip('Stop the agent reading Family'), findsOneWidget);
    });
  });
}
