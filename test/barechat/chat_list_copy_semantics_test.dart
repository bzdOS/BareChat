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
    SharedPreferences.setMockInitialValues({'whats_new_seen_version': 'test-version'});
    await BareChatBackend().init();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({'whats_new_seen_version': 'test-version'});
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  BCRoom room(String id, {String? name, bool hasNewMessages = false, int notificationCount = 0}) =>
      BCRoom(id, name: name ?? id, hasNewMessages: hasNewMessages, notificationCount: notificationCount);

  Widget chatListOf(List<BCRoom> rooms) {
    final router = GoRouter(initialLocation: '/', routes: [
      GoRoute(path: '/', builder: (context, state) => BCChatList(rooms: rooms, isLoggedIn: true)),
      GoRoute(path: '/bc/login', builder: (context, state) => const Scaffold(body: Text('fake login screen'))),
      GoRoute(path: '/bc/rooms/:roomid', builder: (context, state) => const Scaffold(body: Text('fake room screen'))),
      GoRoute(path: '/bc/whatsnew', builder: (context, state) => const Scaffold(body: Text('fake whatsnew screen'))),
    ]);
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  Future<void> pumpChatList(WidgetTester tester, List<BCRoom> rooms, {Size size = const Size(400, 900)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(chatListOf(rooms));
    await tester.pumpAndSettle();
  }

  group('TASK 2: "All" filter chip no longer carries a restating tooltip', () {
    testWidgets('the All chip has no tooltip, but another filter chip still does', (tester) async {
      final rooms = [
        room('!a:s.org', name: 'Alpha Room', hasNewMessages: true, notificationCount: 1),
        room('!b:s.org', name: 'Beta Room'),
      ];
      await pumpChatList(tester, rooms);

      // The "All (N total · M unread)" chip label is present...
      final allChip = find.textContaining('All (');
      expect(allChip, findsOneWidget);
      // ...but not wrapped in a Tooltip anymore: 'Show all chats' merely
      // restated "All" in different words — a second, synonymous
      // accessible name for the same chip (device accessibility-tree pass
      // on the Android test device).
      expect(
        find.ancestor(of: allChip, matching: find.byType(Tooltip)),
        findsNothing,
      );
      expect(find.byTooltip('Show all chats'), findsNothing);

      // A different filter chip's tooltip carries real information the
      // label doesn't ("pending") and is deliberately untouched.
      expect(find.byTooltip('Show pending invites'), findsOneWidget);
    });
  });

  group('TASK 3: search/long-press hint consolidation preserves every fact', () {
    testWidgets('consolidated line renders, the two separate originals are gone', (tester) async {
      await pumpChatList(tester, const []);

      expect(
        find.text('Search finds rooms and messages — long-press a chat to mute it or mark it unread.'),
        findsOneWidget,
      );
      expect(find.text('Search finds rooms and messages.'), findsNothing);
      expect(find.text('Long-press a chat to mute it or mark it unread.'), findsNothing);

      // The page-opening hint above the search bar is untouched — it isn't
      // a redundant restatement of the search-tip block, and it's cited by
      // requirements/audit/spaces_rooms.xml, so it was deliberately left
      // as-is.
      expect(find.text('Find and open your chats here.'), findsOneWidget);
    });
  });
}
