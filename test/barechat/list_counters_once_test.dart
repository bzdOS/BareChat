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
import 'package:flutter/rendering.dart';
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

  Future<void> pumpAt(
    WidgetTester tester,
    List<BCRoom> rooms,
    Size size,
  ) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(chatListOf(rooms));
    await tester.pumpAndSettle();
  }

  testWidgets('narrow list: each count shown once, chips short and untruncated', (
    tester,
  ) async {
    final rooms = [
      for (var i = 0; i < 81; i++)
        room(
          '!r$i:s.org',
          name:
              'Room ${String.fromCharCode(97 + i % 26)}${String.fromCharCode(97 + i ~/ 26)}',
          hasNewMessages: i < 63,
        ),
    ];
    await pumpAt(tester, rooms, const Size(320, 800));
    expect(tester.takeException(), isNull);

    // The header owns both numbers.
    final header = find.byWidgetPredicate(
      (w) => w is Text && (w.data ?? '').startsWith('Chats'),
    );
    expect(header, findsOneWidget);
    final nums = RegExp(r'\d+')
        .allMatches(tester.widget<Text>(header).data!)
        .map((m) => int.parse(m.group(0)!))
        .toList();
    expect(nums, [81]);

    // The unread count lives on the Unread chip, once.
    final unreadChip = find.text('Unread (63)');
    expect(unreadChip, findsOneWidget);

    // The All chip is short and carries no number.
    final all = find.text('All');
    expect(all, findsOneWidget);
    expect(tester.widget<Text>(all).overflow, isNot(TextOverflow.ellipsis));
    // No other Text in the chip row repeats the totals.
    expect(find.textContaining('81'), findsOneWidget); // header only
    expect(find.textContaining('63'), findsOneWidget); // Unread chip only
    // Chips are not clipped. (Header truncation is not asserted: the test
    // font is Ahem, 1em per glyph, so any real title would "truncate" here.)
    for (final f in [all, unreadChip]) {
      final para = tester.renderObject<RenderParagraph>(f);
      expect(para.didExceedMaxLines, isFalse, reason: 'chip truncated');
    }
    final box = tester.getRect(all);
    expect(box.right, lessThanOrEqualTo(320));
  });
}
