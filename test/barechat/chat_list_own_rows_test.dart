// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The agent and hub rows are not rooms: they stay on the list whatever it has
// to say about rooms, and a filter or a search hides them as it always did.
import 'dart:async';

import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/fake_hub_core.dart';
import 'support/finders.g.dart';

/// A signed-in account without rooms whose first sync has not ended; with
/// [pollFails] every poll is refused.
class _Backend implements MatrixBackend {
  bool pollFails = false;
  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() => pollFails
      ? Future.error(Exception('HTTP 500'))
      : Completer<BCSyncResult?>().future;
  @override
  bool get isLoggedIn => true;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _mount(
  WidgetTester tester, {
  List<BCRoom>? rooms,
  MatrixBackend? backend,
  BCChatFilter filter = BCChatFilter.all,
  bool manualOrder = false,
}) async {
  PackageInfo.setMockInitialValues(
    appName: 'BareChat',
    packageName: 'chat.barechat.barechat',
    version: 'test-version',
    buildNumber: '1',
    buildSignature: '',
  );
  SharedPreferences.setMockInitialValues({
    'whats_new_seen_version': 'test-version',
  });
  FlutterSecureStorage.setMockInitialValues(<String, String>{});
  await AppState().setRoomListFilter(filter.name);
  await AppState().setManualOrder(manualOrder);
  final savedAgent = AgentStore.instance;
  final savedHub = HubCore.instance;
  AgentStore.instance = AgentStore();
  HubCore.instance = FakeHub().core();
  BareChatBackend.injectTestBackend(backend ?? _Backend());
  addTearDown(() {
    AgentStore.instance = savedAgent;
    HubCore.instance = savedHub;
    BareChatBackend.resetBackend();
  });
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCChatList(rooms: rooms, isLoggedIn: true),
    ),
  );
  // no pumpAndSettle: the first-sync spinner never comes to rest
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _ownRows(Matcher matcher) {
  expect(AgentListEntryFinders.agentListEntrySetup, matcher);
  expect(HubOverviewFinders.entry, matcher);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('before the first sync ends', (tester) async {
    final handle = tester.ensureSemantics();
    await _mount(tester);
    expect(
      tester.widgetList(find.byType(CircularProgressIndicator)),
      isNotEmpty,
    );
    _ownRows(findsOneWidget);
    handle.dispose();
  });

  testWidgets('when the first sync failed', (tester) async {
    final handle = tester.ensureSemantics();
    final backend = _Backend()..pollFails = true;
    await _mount(tester, backend: backend);
    await BareChatBackend().startSync();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widgetList(find.byType(CircularProgressIndicator)), isEmpty);
    _ownRows(findsOneWidget);
    BareChatBackend().stopSync();
    await tester.pump();
    handle.dispose();
  });

  testWidgets('after the last room is gone', (tester) async {
    final handle = tester.ensureSemantics();
    await _mount(tester, rooms: [BCRoom('!r:localhost', name: 'Room')]);
    _ownRows(findsOneWidget);
    await _mount(tester, rooms: []);
    expect(ChatlistFinders.roomRow, findsNothing);
    _ownRows(findsOneWidget);
    handle.dispose();
  });

  testWidgets('in manual order', (tester) async {
    final handle = tester.ensureSemantics();
    await _mount(
      tester,
      rooms: [BCRoom('!r:localhost', name: 'Room')],
      manualOrder: true,
    );
    expect(ChatlistFinders.roomRow, findsOneWidget);
    _ownRows(findsOneWidget);
    handle.dispose();
  });

  for (final empty in [true, false]) {
    testWidgets('a filter hides them, ${empty ? 'no rooms' : 'with a room'}', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _mount(
        tester,
        rooms: empty
            ? []
            : [BCRoom('!r:localhost', name: 'Room', unreadCount: 1)],
        filter: BCChatFilter.unread,
      );
      _ownRows(findsNothing);
      handle.dispose();
    });
  }
  testWidgets('a search hides them until it is cleared', (tester) async {
    final handle = tester.ensureSemantics();
    await _mount(tester, rooms: []);
    await tester.enterText(ChatlistFinders.searchField, 'zzz');
    // the search is applied after a short pause in typing
    await tester.pump(const Duration(milliseconds: 300));
    _ownRows(findsNothing);
    await tester.enterText(ChatlistFinders.searchField, '');
    await tester.pump(const Duration(milliseconds: 300));
    // the agent row comes back once it has read the store again
    await tester.pump(const Duration(milliseconds: 100));
    _ownRows(findsOneWidget);
    handle.dispose();
  });
}
