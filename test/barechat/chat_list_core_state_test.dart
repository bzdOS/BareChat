// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The chat list screen draws what the Rust core's ChatListModel decides:
// invites first, then the favourites section, then the active rooms (unread
// before read), then the collapsed inactive section; a space's child room is
// not listed on its own. Behaviour test over the real BCChatList screen.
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
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatlistKeys;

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
  final recent = nowMs - const Duration(hours: 2).inMilliseconds;
  final earlier = nowMs - const Duration(days: 2).inMilliseconds;
  final dayAgo = nowMs - const Duration(days: 1).inMilliseconds;
  final old = nowMs - const Duration(days: 90).inMilliseconds;

  List<BCRoom> rooms() => [
    BCRoom('!read:s.org', name: 'Read room', latestEventTime: earlier),
    BCRoom('!muted:s.org', name: 'Muted room', latestEventTime: recent)
      ..isMuted = true,
    BCRoom('!dead:s.org', name: 'Dead room', latestEventTime: old),
    BCRoom(
      '!fav:s.org',
      name: 'Fav room',
      latestEventTime: earlier,
      isFavourite: true,
    ),
    BCRoom(
      '!unread:s.org',
      name: 'Unread room',
      latestEventTime: earlier,
      notificationCount: 3,
      hasNewMessages: true,
    ),
    BCRoom(
      '!invite:s.org',
      name: 'Invite room',
      membership: BCMembership.invite,
      latestEventTime: old,
    ),
    BCRoom(
      '!space:s.org',
      name: 'The space',
      isSpace: true,
      latestEventTime: dayAgo,
      spaceChildren: const ['!child:s.org'],
    ),
    BCRoom('!child:s.org', name: 'Child room', latestEventTime: recent),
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

  /// Top-to-bottom names of the drawn rows and section headers.
  List<String> drawnOrder(WidgetTester tester) {
    final entries = <MapEntry<double, String>>[];
    void add(Finder f, String label) {
      for (final e in f.evaluate()) {
        entries.add(
          MapEntry(
            tester.getTopLeft(find.byElementPredicate((x) => x == e)).dy,
            label,
          ),
        );
      }
    }

    add(find.byKey(ChatlistKeys.favouritesSectionHeader), 'FAVOURITES');
    add(find.byKey(ChatlistKeys.inactiveSectionHeader), 'INACTIVE');
    for (final r in rooms()) {
      add(find.byKey(ChatlistKeys.roomTooltip(r.id)), r.name!);
    }
    entries.sort((a, b) => a.key.compareTo(b.key));
    return [for (final e in entries) e.value];
  }

  testWidgets('core order: invite, favourites header + fav, unread, then the '
      'rest by recency, then the inactive header; the space child is hidden', (
    tester,
  ) async {
    await pump(tester, rooms());
    expect(drawnOrder(tester), [
      'Invite room',
      'FAVOURITES',
      'Fav room',
      'Unread room',
      'Muted room',
      'The space',
      'Read room',
      'INACTIVE',
    ]);
    expect(find.text('Child room'), findsNothing);
    expect(find.text('Dead room'), findsNothing);
  });

  testWidgets('the inactive section lists the old room once expanded', (
    tester,
  ) async {
    await pump(tester, rooms());
    await tester.tap(find.byKey(ChatlistKeys.inactiveSectionHeader));
    await tester.pumpAndSettle();
    expect(drawnOrder(tester).last, 'Dead room');
  });
}
