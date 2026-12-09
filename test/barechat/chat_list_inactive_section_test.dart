// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The chat list keeps rooms with no recent activity out of the main list and
// in one collapsed "Inactive (N)" section at the bottom (generic Matrix rule,
// see room_activity.dart). Search still reaches them; expansion persists.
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

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final recent = nowMs - const Duration(days: 1).inMilliseconds;
  final old = nowMs - const Duration(days: 90).inMilliseconds;

  List<BCRoom> fakeRooms() => [
    BCRoom('!live:s.org', name: 'Live chat', latestEventTime: recent),
    BCRoom(
      '!oldunread:s.org',
      name: 'Old but unread',
      latestEventTime: old,
      notificationCount: 2,
    ),
    BCRoom('!dead1:s.org', name: 'Dead one', latestEventTime: old),
    BCRoom('!dead2:s.org', name: 'Dead two', latestEventTime: old),
    BCRoom('!dead3:s.org', name: 'Dead three', latestEventTime: old),
  ];

  Widget app(List<BCRoom> rooms) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (c, s) => const Scaffold(body: Text('fake room screen')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (c, s) => const Scaffold(body: Text('fake whatsnew')),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (c, s) => const Scaffold(body: Text('fake login')),
        ),
      ],
    );
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  Future<void> pump(WidgetTester tester, List<BCRoom> rooms) async {
    tester.view.physicalSize = const Size(1280, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(rooms));
    await tester.pumpAndSettle();
  }

  testWidgets('inactive rooms leave the main list, header shows the count', (
    tester,
  ) async {
    await pump(tester, fakeRooms());
    expect(find.text('Live chat'), findsOneWidget);
    expect(find.text('Old but unread'), findsOneWidget);
    expect(find.text('Dead one'), findsNothing);
    expect(find.text('Dead two'), findsNothing);
    expect(find.text('Inactive (3)'), findsOneWidget);
  });

  testWidgets('tapping the header expands, persists, and tapping again hides', (
    tester,
  ) async {
    await pump(tester, fakeRooms());
    await tester.tap(find.text('Inactive (3)'));
    await tester.pumpAndSettle();
    expect(find.text('Dead one'), findsOneWidget);
    expect(find.text('Dead three'), findsOneWidget);
    final p = await SharedPreferences.getInstance();
    expect(p.getBool('inactive_section_expanded'), isTrue);

    await tester.tap(find.text('Inactive (3)'));
    await tester.pumpAndSettle();
    expect(find.text('Dead one'), findsNothing);
    expect(p.getBool('inactive_section_expanded'), isFalse);
  });

  testWidgets('persisted expanded state is restored on a fresh list', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
      'inactive_section_expanded': true,
    });
    await pump(tester, fakeRooms());
    expect(find.text('Dead one'), findsOneWidget);
  });

  testWidgets('search finds an inactive room while the section is collapsed', (
    tester,
  ) async {
    await pump(tester, fakeRooms());
    expect(find.text('Dead two'), findsNothing);
    await tester.enterText(find.byType(TextField).first, 'Dead two');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Dead two'), findsWidgets);
    expect(find.text('Dead one'), findsNothing);
  });

  testWidgets('no inactive rooms means no section header', (tester) async {
    await pump(tester, [
      BCRoom('!a:s.org', name: 'Alpha', latestEventTime: recent),
      BCRoom('!b:s.org', name: 'Beta'),
    ]);
    expect(find.textContaining('Inactive'), findsNothing);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);
  });

  testWidgets('a room that gets a new event moves back to the main list', (
    tester,
  ) async {
    final rooms = fakeRooms();
    await pump(tester, rooms);
    expect(find.text('Inactive (3)'), findsOneWidget);
    final updated = [
      for (final r in rooms)
        if (r.id == '!dead1:s.org')
          BCRoom(r.id, name: r.name, latestEventTime: recent)
        else
          r,
    ];
    await tester.pumpWidget(app(updated));
    await tester.pumpAndSettle();
    expect(find.text('Dead one'), findsOneWidget);
    expect(find.text('Inactive (2)'), findsOneWidget);
  });
}
