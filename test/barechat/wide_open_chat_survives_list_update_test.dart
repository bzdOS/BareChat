// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Wide (desktop) window on /bc/rooms: a room is open in the right pane and the
// chat-list search filter is active. A new message for that room (the backend
// merges the room with a fresh latest event and notifies, as a sync does) and
// further room-list updates must leave the two-pane layout and the open chat
// as they were: the pane is not closed and the layout does not turn list-only.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/adaptive_chat_shell.dart';
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'b3_chat_view_harness.dart';

class _Backend extends B3ChatBackend {
  @override
  bool get isLoggedIn => true;
  @override
  Future<List<BCRoom>> getRooms() async => const [];
}

void _notify() =>
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    BareChatBackend().notifyListeners();

BCEvent _msg(String id, String body, int ts) => BCEvent(
  id,
  senderId: '@bob:localhost',
  senderName: 'Bob',
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final viaRoute in [false, true])
  testWidgets('wide, room open ${viaRoute ? 'by route /bc/rooms/<id>' : 'in the pane of /bc/rooms'}, search filter active: new messages keep the open chat', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({'whats_new_seen_version': 'test-version'});
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    BareChatBackend.injectTestBackend(_Backend());
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime.now().millisecondsSinceEpoch;
    BareChatBackend().syncStoreForTest.merge([
      BCRoom('!r:localhost', name: 'scn-room', memberCount: 2, latestEvent: _msg(r'$a', 'first', now), latestEventTime: now),
      BCRoom('!o:localhost', name: 'other-room', memberCount: 2, latestEvent: _msg(r'$b', 'x', now - 5), latestEventTime: now - 5),
    ]);

    final router = GoRouter(
      initialLocation: viaRoute ? '/bc/rooms/!r:localhost' : '/bc/rooms',
      routes: [
        GoRoute(
          path: '/bc/rooms',
          pageBuilder: (_, _) => MaterialPage(child: BCSpacesRailShell(child: const BCChatList())),
          routes: [
            GoRoute(
              path: ':roomid',
              pageBuilder: (_, s) => MaterialPage(
                child: BCSpacesRailShell(
                  child: AdaptiveChatShell(chat: BCChatView(roomId: s.pathParameters['roomid']!)),
                ),
              ),
            ),
          ],
        ),
        GoRoute(path: '/bc/login', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/bc/whatsnew', builder: (_, _) => const SizedBox()),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ));
    Future<void> settle([int n = 8]) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
    }

    await settle();
    expect(find.byType(ShellFrame), findsOneWidget, reason: 'wide /bc/rooms is the three-column shell');

    // The search filter is active.
    await tester.enterText(find.byType(TextField).first, 'scn');
    await settle();
    expect(find.text('other-room'), findsNothing);

    // Open the room in the pane (or it is already open by the route).
    if (!viaRoute) {
      await tester.tap(find.text('scn-room').first);
      await settle();
    }
    expect(find.byType(BCChatView), findsOneWidget);

    // A new message arrives for the open room; the sync notifies.
    for (var n = 1; n <= 3; n++) {
      final ts = now + n * 1000;
      BareChatBackend().syncStoreForTest.merge([
        BCRoom('!r:localhost', name: 'scn-room', memberCount: 2, latestEvent: _msg('\$m$n', 'hello-from-b-$n', ts), latestEventTime: ts, notificationCount: n),
      ]);
      _notify();
      await settle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ShellFrame), findsOneWidget, reason: 'the two-pane layout is gone after message $n');
      expect(find.byType(BCChatView), findsOneWidget, reason: 'the open chat was closed by message $n');
    }
    // A room list update with an unrelated room.
    BareChatBackend().syncStoreForTest.merge([
      BCRoom('!n:localhost', name: 'scn-new', memberCount: 2, latestEvent: _msg(r'$n', 'n', now + 9000), latestEventTime: now + 9000),
    ]);
    _notify();
    await settle();
    expect(find.byType(ShellFrame), findsOneWidget);
    expect(find.byType(BCChatView), findsOneWidget);
    expect(find.text('scn-new'), findsWidgets, reason: 'the filter still applies and lists the matching new room');
    expect(find.text('other-room'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField).first).controller?.text, 'scn', reason: 'the search filter text is kept');
    await tester.pump(const Duration(seconds: 5));
  });
}

