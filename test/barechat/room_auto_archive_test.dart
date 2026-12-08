// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-FIND-009: "Archive inactive rooms automatically". A room whose last
// activity is older than the chosen number of days is treated as archived in
// the chat list (local view rule, nothing written to the server). Behaviour
// only: the pure predicate/filter, and the real BCChatList under the
// "archived" filter.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime.utc(2026, 6, 1, 12);
int _ago(int days) =>
    _now.subtract(Duration(days: days)).millisecondsSinceEpoch;

BCRoom _room(
  String id, {
  int? sortTime,
  int notif = 0,
  int highlight = 0,
  bool fav = false,
  bool archived = false,
  BCMembership membership = BCMembership.join,
}) => BCRoom(
  '!$id:s.org',
  name: id,
  membership: membership,
  latestEventTime: sortTime ?? 0,
  notificationCount: notif,
  highlightCount: highlight,
  isFavourite: fav,
  isArchived: archived,
);

List<String> _main(List<BCRoom> rs, int days) => filterByArchived(
  rs,
  showArchived: false,
  inactiveDays: days,
  now: _now,
).map((r) => r.name!).toList();

List<String> _arch(List<BCRoom> rs, int days) => filterByArchived(
  rs,
  showArchived: true,
  inactiveDays: days,
  now: _now,
).map((r) => r.name!).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('auto-archive inactive rooms (REQ-FIND-009)', () {
    test('off: nothing is hidden however old', () {
      final rs = [_room('old', sortTime: _ago(2000))];
      expect(_main(rs, 0), ['old']);
      expect(_arch(rs, 0), isEmpty);
    });

    test('30 days: 31 days old is archived, not in main', () {
      final rs = [_room('old', sortTime: _ago(31))];
      expect(_main(rs, 30), isEmpty);
      expect(_arch(rs, 30), ['old']);
    });

    test('30 days: 29 days old stays in main', () {
      final rs = [_room('fresh', sortTime: _ago(29))];
      expect(_main(rs, 30), ['fresh']);
      expect(_arch(rs, 30), isEmpty);
    });

    test('unread notifications or highlights keep the room in main', () {
      final rs = [
        _room('n', sortTime: _ago(400), notif: 2),
        _room('h', sortTime: _ago(400), highlight: 1),
      ];
      expect(_main(rs, 30), ['n', 'h']);
    });

    test('favourite stays in main', () {
      expect(_main([_room('f', sortTime: _ago(400), fav: true)], 30), ['f']);
    });

    test('invite stays in main', () {
      final rs = [
        _room('i', sortTime: _ago(400), membership: BCMembership.invite),
      ];
      expect(_main(rs, 30), ['i']);
    });

    test('unknown activity time (0) stays in main', () {
      expect(_main([_room('z', sortTime: 0)], 30), ['z']);
    });

    test('own archived tag stays archived with the setting off', () {
      final rs = [_room('a', sortTime: _ago(1), archived: true)];
      expect(_main(rs, 0), isEmpty);
      expect(_arch(rs, 0), ['a']);
    });

    test('a new event brings the room back to main', () {
      final old = _room('r', sortTime: _ago(100));
      expect(_arch([old], 30), ['r']);
      final revived = old.copyWith(activityTime: _now.millisecondsSinceEpoch);
      expect(_main([revived], 30), ['r']);
      expect(_arch([revived], 30), isEmpty);
    });

    test('predicate does not touch the room (no server tag written)', () {
      final r = _room('old', sortTime: _ago(100));
      expect(isEffectivelyArchived(r, inactiveDays: 30, now: _now), isTrue);
      expect(r.isArchived, isFalse);
      expect(r.tags, isEmpty);
    });
  });

  group('chat list widget', () {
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

    Future<void> pumpList(WidgetTester tester, List<BCRoom> rooms) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
          ),
          GoRoute(
            path: '/bc/login',
            builder: (c, s) => const Scaffold(body: Text('login')),
          ),
          GoRoute(
            path: '/bc/whatsnew',
            builder: (c, s) => const Scaffold(body: Text('whatsnew')),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final rooms = [
      BCRoom(
        '!old:s.org',
        name: 'OldDeadRoom',
        membership: BCMembership.join,
        latestEventTime: nowMs - const Duration(days: 100).inMilliseconds,
      ),
      BCRoom(
        '!new:s.org',
        name: 'LiveRoom',
        membership: BCMembership.join,
        latestEventTime: nowMs - const Duration(days: 1).inMilliseconds,
      ),
    ];

    for (final archivedView in [false, true]) {
      testWidgets(
        'setting on, ${archivedView ? 'archived' : 'all'} filter',
        (tester) async {
          SharedPreferences.setMockInitialValues({
            'whats_new_seen_version': 'test-version',
          });
          await AppState().setDouble(SettingKeys.autoArchiveInactiveDays, 30);
          await AppState().setRoomListFilter(
            (archivedView ? BCChatFilter.archived : BCChatFilter.all).name,
          );
          await pumpList(tester, rooms);
          expect(
            find.text('OldDeadRoom'),
            archivedView ? findsOneWidget : findsNothing,
          );
          expect(
            find.text('LiveRoom'),
            archivedView ? findsNothing : findsOneWidget,
          );
          await AppState().setDouble(SettingKeys.autoArchiveInactiveDays, 0);
          await AppState().setRoomListFilter(BCChatFilter.all.name);
        },
      );
    }
  });
}
