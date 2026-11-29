// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// UX cleanup on lib/barechat/ui/chat_list.dart, following the same house
// style as test/barechat/login_intro_copy_test.dart. A device
// accessibility-tree pass on the Android test device (Android 16) found the "All (N
// total)" filter chip exposing two accessibility nodes with identical
// bounds ("All (5 total)" + "Show all chats") — a Tooltip restating the
// chip's own label in different words — plus three stacked hint lines under
// the search bar where two were true near-duplicates.
//
// This drives the real BCChatList widget through its DI seam (rooms:
// ..., isLoggedIn: ...), same setup as chat_list_di_seam_test.dart, so a
// regression in the real file produces the same test failure here.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Same ordering precedent as chat_list_di_seam_test.dart's own setUpAll:
    // SharedPreferences MUST be mocked before BareChatBackend().init(),
    // in the same callback, or the real backend init hangs indefinitely
    // waiting on a platform channel with no mock registered.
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

  BCRoom room(
    String id, {
    String? name,
    bool hasNewMessages = false,
    int notificationCount = 0,
  }) => BCRoom(
    id,
    name: name ?? id,
    hasNewMessages: hasNewMessages,
    notificationCount: notificationCount,
  );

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

  Future<void> pumpChatList(
    WidgetTester tester,
    List<BCRoom> rooms, {
    Size size = const Size(400, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(chatListOf(rooms));
    await tester.pumpAndSettle();
  }

  Future<void> searchAndClick(WidgetTester tester, Offset Function(Finder) at) async {
    final rooms = [
      room('!a:s.org', name: 'Alpha Room'),
      room('!b:s.org', name: 'scn-unique-zebra'),
      room('!c:s.org', name: 'Gamma Room'),
    ];
    await pumpChatList(tester, rooms, size: const Size(1280, 800));
    await tester.enterText(find.byType(TextField).first, 'scn-unique');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    final nameFinder = find.byWidgetPredicate(
      (w) => w is Text && w.textSpan != null &&
          w.textSpan!.toPlainText() == 'scn-unique-zebra',
    );
    expect(nameFinder, findsOneWidget);
    final p = at(nameFinder);
    final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: Offset.zero);
    await g.moveTo(p);
    await tester.pump();
    await g.down(p);
    await g.up();
    await tester.pumpAndSettle();
    expect(find.text('fake room screen'), findsOneWidget,
        reason: 'click at $p did not open the chat');
    await g.removePointer();
  }

  group('search result click opens chat', () {
    testWidgets('click on the room name text', (tester) async {
      await searchAndClick(tester, (f) => tester.getCenter(f));
    });
    testWidgets('click on the tile body below the name', (tester) async {
      await searchAndClick(tester, (f) {
        final r = tester.getRect(f);
        return Offset(r.left + 20, r.bottom + 10);
      });
    });
  });
}
