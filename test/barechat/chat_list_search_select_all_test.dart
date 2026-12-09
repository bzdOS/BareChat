// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Ctrl+A in the chat-list search field selects all of its text (Windows),
// also with a Russian-layout character on the key event.
// (setup copied from chat_list_agent_row_search_test.dart)
// The on-device agent row belongs to the plain chat list only: while search
// text is typed or a filter other than "all" is chosen it must not show, or it
// sits above the only match and takes clicks meant for the room.
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentListEntryKeys, ChatlistKeys;

/// In-memory secure storage: the agent row reads its store before it shows
/// anything, so the store must answer (no key: the add-a-key row).
class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => null;
}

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
    AgentStore.instance = AgentStore(secure: _MemSecure());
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

  Future<void> openDirectFilter(WidgetTester tester) async {
    await tester.tap(find.byKey(ChatlistKeys.moreFilters));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<Object>, 'Direct (1)'),
    );
    await tester.pumpAndSettle();
  }

  // The search applies after a 250 ms debounce timer, which pumpAndSettle
  // alone does not wait for.
  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }


  Future<void> selectAllThenBackspace(WidgetTester tester, String? ch) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await pumpChatList(tester, [room('!a:s.org', name: 'other room')]);
    final field = find.byKey(ChatlistKeys.searchField);
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'agent-two-152047');
    await tester.pump(const Duration(milliseconds: 300));
    final ctrl = tester.widget<TextField>(field).controller!;
    ctrl.selection = const TextSelection.collapsed(offset: 14);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA, character: ch);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump(const Duration(milliseconds: 300));
    final text = ctrl.text;
    debugDefaultTargetPlatformOverride = null;
    expect(text, '');
  }

  testWidgets('Ctrl+A then Backspace empties the search field (windows)', (
    tester,
  ) async {
    await selectAllThenBackspace(tester, null);
  });

  testWidgets('same with a Cyrillic character on the A key (RU layout)', (
    tester,
  ) async {
    await selectAllThenBackspace(tester, '\u0444');
  });
}
