// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Narrow (phone-width, bottom tabs) window with the app's real routes: a room is
// opened from the filtered list by tapping it, the chat-list search filter is active. New messages raising the unread count (the backend merges the room with a
// fresh latest event and notifies, as a sync does) and further room-list
// updates must leave the open chat and the route as they were.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/shell_nav.dart';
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

  testWidgets('narrow 800x600, room opened from the filtered list: new messages and unread updates keep the open chat', (tester) async {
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
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final now = DateTime.now().millisecondsSinceEpoch;
    BareChatBackend().syncStoreForTest.merge([
      BCRoom('!r:localhost', name: 'scn-room', memberCount: 2, latestEvent: _msg(r'$a', 'first', now), latestEventTime: now),
      BCRoom('!o:localhost', name: 'other-room', memberCount: 2, latestEvent: _msg(r'$b', 'x', now - 5), latestEventTime: now - 5),
    ]);

    final router = GoRouter(initialLocation: '/bc/rooms', routes: AppRoutes.routes);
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
    expect(find.byType(ShellTabBar), findsOneWidget, reason: 'the 800 px window is the narrow layout with bottom tabs');

    // The search filter is active.
    await tester.enterText(find.byType(TextField).first, 'scn');
    await settle();
    expect(find.text('other-room'), findsNothing);

    await tester.tap(find.text('scn-room').first);
    await settle();
    expect(find.byType(BCChatView), findsOneWidget);
    String loc() => router.routerDelegate.currentConfiguration.uri.toString();
    expect(loc(), contains('/bc/rooms/'));
    final opened = loc();

    // A new message arrives for the open room; the sync notifies.
    for (var n = 1; n <= 3; n++) {
      final ts = now + n * 1000;
      BareChatBackend().syncStoreForTest.merge([
        BCRoom('!r:localhost', name: 'scn-room', memberCount: 2, latestEvent: _msg('\$m$n', 'hello-from-b-$n', ts), latestEventTime: ts, notificationCount: n),
      ]);
      _notify();
      await settle();
      expect(tester.takeException(), isNull);
      expect(loc(), opened, reason: 'the route left the room after message $n');
      expect(find.byType(BCChatView), findsOneWidget, reason: 'the open chat was closed by message $n');
    }
    // A room list update with an unrelated room.
    BareChatBackend().syncStoreForTest.merge([
      BCRoom('!n:localhost', name: 'scn-new', memberCount: 2, latestEvent: _msg(r'$n', 'n', now + 9000), latestEventTime: now + 9000),
    ]);
    _notify();
    await settle();
    expect(loc(), opened);
    expect(find.byType(BCChatView), findsOneWidget);
    // Falsification of the probe: leaving the room by route is seen by it.
    router.go('/bc/rooms');
    await settle();
    expect(find.byType(BCChatView), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  // The nested compositor tiles a second app window next to the first, so the
  // first window shrinks below the wide breakpoint while its chat is open in the
  // wide layout's pane. The chat must stay open (as the route of that room).
  testWidgets('window shrinks from wide to narrow with a room open in the pane: the chat stays open', (tester) async {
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
    ]);
    final router = GoRouter(initialLocation: '/bc/rooms', routes: AppRoutes.routes);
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
    await tester.tap(find.text('scn-room').first);
    await settle();
    expect(find.byType(BCChatView), findsOneWidget, reason: 'wide: the chat is open in the pane');

    tester.view.physicalSize = const Size(700, 900);
    await settle();
    expect(tester.takeException(), isNull);
    expect(find.byType(BCChatView), findsOneWidget, reason: 'the chat was dropped when the window became narrow');
    await tester.pump(const Duration(seconds: 5));
  });
}

