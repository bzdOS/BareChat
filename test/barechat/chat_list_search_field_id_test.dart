// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The chat list's search field carries the schema Semantics identifier
// `chatlist.search-field` on its own text-field node (scenarios find it by id,
// never by visible text), and keeps the REQ-PLAT-058 label.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'support/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show ChatlistIds;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Same harness ordering as chat_list_di_seam_test.dart: prefs mock and
    // PackageInfo mock BEFORE BareChatBackend().init() (the backend init
    // transitively touches SharedPreferences and hangs without the mock),
    // and whats_new_seen_version pinned so _maybeShowWhatsNew does not push
    // the whatsnew route out from under the tests.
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
    await BareChatBackend().init();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  BCRoom room(String id, {String? name, bool isDirectChat = false}) =>
      BCRoom(id, name: name ?? id, isDirectChat: isDirectChat);

  Widget chatListOf(List<BCRoom> rooms) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              BCChatList(rooms: rooms, isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) =>
              const Scaffold(body: Text('fake login screen')),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) =>
              const Scaffold(body: Text('fake room screen')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) =>
              const Scaffold(body: Text('fake whatsnew screen')),
        ),
      ],
    );
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  Future<void> pumpChatList(WidgetTester tester, List<BCRoom> rooms) async {
    // 1280x720: the win repro window, where the chip row is a Wrap (both
    // dimensions >= 600) and no chip is clipped or scrolled off to the side.
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(chatListOf(rooms));
    await tester.pumpAndSettle();
  }

  // The search applies after a 250 ms debounce timer, which pumpAndSettle
  // alone does not wait for.
  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }

  testWidgets('the search field is one text-field node with the id and the label', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpChatList(tester, [room('!a:s.org', name: 'scen-04182623')]);
    final nodes = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      // A merged-up child is part of its parent's node, not a node of its own.
      if (!n.isMergedIntoParent &&
          n.getSemanticsData().identifier == ChatlistIds.searchField) {
        nodes.add(n);
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(rootSemanticsNodeOf(tester));
    expect(nodes, hasLength(1));
    final data = nodes.single.getSemanticsData();
    expect(data.flagsCollection.isTextField, isTrue);
    expect(
      data.label,
      contains(L10n.of(tester.element(find.byType(BCChatList))).chatListSearchChatsSemantics),
    );
    await search(tester, 'scen');
    expect(find.textContaining('scen'), findsWidgets);
    expect(
      find.textContaining(RegExp('match', caseSensitive: false)),
      findsWidgets,
    );
    handle.dispose();
  });
}
