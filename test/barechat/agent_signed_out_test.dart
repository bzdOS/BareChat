// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The agent without a Matrix account: reachable from the login screen, its
// conversations and reminders work, the tools that need an account are not
// offered, and the room list says why the Matrix chats are missing instead of
// looking like the user has none.
import 'dart:convert';

import 'package:barechat/barechat/agent/agent_chat_sources.dart';
import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/domain/room_access.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_home_page.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentChatKeys, AgentHomeKeys, AgentListEntryKeys, LoginKeys;
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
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

AgentStore _keyed() => AgentStore(
  secure: _MemSecure()..m['agent_api_key_opencode_go_v1'] = 'sk-test-fake',
);

void main() {
  late MockMatrixBackend mock;
  late List<Map<String, Object?>> events;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AgentLog.reset();
    events = [];
    AgentLog.tap = events.add;
    mock = MockMatrixBackend();
    BareChatBackend.injectTestBackend(mock);
    // A room left in the store by a session: what a signed-out agent must not see.
    BareChatBackend().syncStoreForTest.merge([
      BCRoom('!family:x', name: 'Family', membership: BCMembership.join),
    ]);
  });
  tearDown(() async {
    BareChatBackend.resetBackend();
    await AgentLog.reset();
  });

  AgentChatSources sources() => AgentChatSources(
    store: AgentStore(secure: _MemSecure()),
    currentConversation: 'c1',
  );

  group('the chats as the agent reads them', () {
    test('without an account there are no rooms, even if the store still holds some', () async {
      expect(sources().signedIn, isFalse);
      expect(sources().rooms(), isEmpty);
      expect(await sources().roomName('!family:x'), isNull);
    });

    test('with an account the same room is listed and named', () async {
      mock.fakeLogin('anna', 'https://x.org');
      expect(sources().signedIn, isTrue);
      expect([for (final r in sources().rooms()) r.name], ['Family']);
      expect(await sources().roomName('!family:x'), 'Family');
    });
  });

  group('list_rooms', () {
    ListRoomsTool tool({required bool? signedIn, List<RoomEntry> mine = const []}) =>
        ListRoomsTool(
          () => const [],
          agentChats: () async => mine,
          access: AgentRoomAccess(),
          matrixSignedIn: signedIn == null ? null : () => signedIn,
        );

    final conv = RoomEntry('agent:c1', 'groceries', isAgentChat: true, isCurrent: true, activity: 5);

    test('signed out: the conversations with the agent, and a note that the Matrix chats are not available', () async {
      final out = jsonDecode(await tool(signedIn: false, mine: [conv]).run({})) as Map;
      expect(out['note'], ListRoomsTool.signedOutNote);
      expect([for (final c in out['chats'] as List) (c as Map)['id']], ['agent:c1']);
    });

    test('signed out and no conversation yet: the note, not "the list is still loading"', () async {
      final out = await tool(signedIn: false).run({});
      expect(out, contains('not signed in'));
      expect(out, isNot(contains('still loading')));
    });

    test('signed in, or not told: the plain list as before', () async {
      for (final s in [true, null]) {
        final out = jsonDecode(await tool(signedIn: s, mine: [conv]).run({}));
        expect(out, isA<List>(), reason: 'signedIn=$s');
      }
    });
  });

  group('the chat', () {
    http.Response reply() => http.Response(
      jsonEncode({
        'choices': [
          {'finish_reason': 'stop', 'message': {'role': 'assistant', 'content': 'hi'}},
        ],
      }),
      200,
      headers: {'content-type': 'application/json'},
    );

    Future<void> say(WidgetTester t, String text) async {
      await t.enterText(find.byKey(AgentChatKeys.agentInput), text);
      await t.pump();
      await t.tap(find.byKey(AgentChatKeys.agentSend));
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 100));
      await t.pumpAndSettle();
    }

    List<String> toolNames(Map request) => [
      for (final t in request['tools'] as List) ((t as Map)['function'] as Map)['name'] as String,
    ];

    Future<List<Map>> open(WidgetTester t) async {
      final requests = <Map>[];
      await t.pumpWidget(_app(AgentChatView(
        client: AgentClient(
          fakeCore(MockClient((r) async {
            requests.add(jsonDecode(r.body) as Map);
            return reply();
          })),
          provider: AgentProvider.openCodeGo,
          model: 'm',
        ),
        store: _keyed(),
      )));
      await t.pumpAndSettle();
      return requests;
    }

    testWidgets('signed out: no search and no sending, the rest stays; the log says which tools', (t) async {
      final requests = await open(t);
      await say(t, 'hello');
      final names = toolNames(requests.single);
      expect(names, isNot(contains('search_messages')));
      expect(names, isNot(contains('send_message_to_contact')));
      expect(names, containsAll(['current_time', 'create_reminder', 'list_rooms', 'read_room']));
      final built = events.singleWhere((e) => e['ev'] == 'tools_built');
      expect(built['matrix_signed_in'], isFalse);
      expect(built['tools'], isNot(contains('search_messages')));
    });

    testWidgets('signed in: the account tools are offered too', (t) async {
      mock.fakeLogin('anna', 'https://x.org');
      final requests = await open(t);
      await say(t, 'hello');
      expect(toolNames(requests.single), containsAll(['search_messages', 'send_message_to_contact']));
    });

    testWidgets('signing in while the chat is open: the next send has the account tools', (t) async {
      final requests = await open(t);
      await say(t, 'one');
      mock.fakeLogin('anna', 'https://x.org');
      await say(t, 'two');
      expect(toolNames(requests[0]), isNot(contains('search_messages')));
      expect(toolNames(requests[1]), contains('search_messages'));
    });
  });

  group('the agent on its own screen', () {
    Future<void> openHome(WidgetTester t, AgentStore store) async {
      t.view.physicalSize = const Size(800, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(_app(AgentHomePage(store: store)));
      await t.pumpAndSettle();
    }

    testWidgets('says what it cannot do without an account, and offers the agent rows', (t) async {
      await openHome(t, AgentStore(secure: _MemSecure()));
      expect(find.byKey(AgentHomeKeys.agentHomeNote), findsOneWidget);
      expect(find.textContaining('not signed in to Matrix'), findsOneWidget);
      expect(find.byKey(AgentListEntryKeys.agentListEntrySetup), findsOneWidget);
    });

    testWidgets('the note is gone once an account is signed in', (t) async {
      mock.fakeLogin('anna', 'https://x.org');
      await openHome(t, AgentStore(secure: _MemSecure()));
      expect(find.byKey(AgentHomeKeys.agentHomeNote), findsNothing);
    });

    testWidgets('with a key: a new chat opens, and the settings are one tap away', (t) async {
      // The list entry looks for the key of the selected provider: Anthropic by default.
      await openHome(t, AgentStore(secure: _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake'));
      await t.tap(find.byKey(AgentListEntryKeys.agentListEntry));
      await t.pumpAndSettle();
      expect(find.byKey(AgentChatKeys.agentInput), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      await t.tap(find.byKey(AgentHomeKeys.agentHomeSettings));
      await t.pumpAndSettle();
      expect(find.byType(AgentSettingsPage), findsOneWidget);
    });
  });

  group('the login screen', () {
    Future<void> openLogin(WidgetTester t, {bool addAccount = false}) async {
      t.view.physicalSize = const Size(800, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(_app(BCLogin(addAccount: addAccount)));
      await t.pumpAndSettle();
    }

    testWidgets('has a way to the agent, and it opens the agent screen', (t) async {
      await openLogin(t);
      await t.tap(find.byKey(LoginKeys.openAgent));
      await t.pumpAndSettle();
      expect(find.byType(AgentHomePage), findsOneWidget);
      expect(events.where((e) => e['ev'] == 'opened' && e['area'] == 'AgentHomePage'), hasLength(1));
    });

    testWidgets('not when adding an account: the user is signed in and has the chat list', (t) async {
      await openLogin(t, addAccount: true);
      expect(find.byKey(LoginKeys.openAgent), findsNothing);
    });
  });
}
