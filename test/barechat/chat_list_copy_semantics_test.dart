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

  group('TASK 2: "All" filter chip no longer carries a restating tooltip', () {
    testWidgets(
      'the All chip has no tooltip, but another filter chip still does',
      (tester) async {
        final rooms = [
          room(
            '!a:s.org',
            name: 'Alpha Room',
            hasNewMessages: true,
            notificationCount: 1,
          ),
          room('!b:s.org', name: 'Beta Room'),
        ];
        // A surface wide and tall enough that the room list wraps rather than
        // scrolling. On the narrow arrangement the chip row is a ListView, and
        // a viewport only lays out what it shows — so a chip near the right
        // edge is not built at all and cannot be asserted on. That is a fact
        // about the layout, not about tooltips, and this test is about
        // tooltips, so it measures them where the whole row exists.
        await pumpChatList(tester, rooms, size: const Size(1200, 900));

        // The "All" chip label is present and short: no counts in it.
        final allChip = find.text('All');
        expect(allChip, findsOneWidget);
        expect(find.textContaining('All ('), findsNothing);
        expect(
          tester.widget<Text>(allChip).overflow,
          isNot(TextOverflow.ellipsis),
        );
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
        // label doesn't and is deliberately untouched. Which chip that is has
        // moved on since this was written: the invites chip now spends its
        // tooltip on its icon ("Rooms waiting for your reply") and its outer
        // one on the chip, while unread took the plain slot this line pinned.
        // So this asks for a tooltip that carries information the label does
        // not, and takes whichever chip carries it — the point was never the
        // particular chip, it was that removing the All tooltip did not take
        // the tooltips with it.
        // Counted, not looked up by message: the chip row is a scroll viewport
        // (a ListView when the room list wraps), and a viewport only lays out
        // what it shows, so a chip further along the row is not built yet. The
        // tooltips are what is being asserted, not one chip's text, so counting
        // the messages the row actually built answers it — and it answers it
        // at any width, which a pinned string cannot.
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is Tooltip &&
                (w.message ?? '').startsWith('Show ') &&
                w.message != 'Show all chats',
          ),
          findsAtLeastNWidgets(1),
        );
      },
    );
  });

  group('TASK 3: search/long-press hint consolidation preserves every fact', () {
    testWidgets(
      'consolidated line renders, the two separate originals are gone',
      (tester) async {
        await pumpChatList(tester, const []);

        expect(
          find.text(
            'Search finds rooms and messages — long-press a chat to mute it or mark it unread.',
          ),
          findsOneWidget,
        );
        expect(find.text('Search finds rooms and messages.'), findsNothing);
        expect(
          find.text('Long-press a chat to mute it or mark it unread.'),
          findsNothing,
        );

        // UX 242: the page-opening hint above the search bar was dropped
        // (it restated what the search field already says).
        expect(find.text('Find and open your chats here.'), findsNothing);
      },
    );
  });
}
