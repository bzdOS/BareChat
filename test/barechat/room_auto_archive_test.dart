// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-FIND-009: "Archive inactive rooms automatically". A room whose last
// activity is older than the chosen number of days is treated as archived in
// the chat list (local view rule, nothing written to the server). The rule
// itself is the core's (chat_list.rs, tests_chat_list_feed.rs); this file
// checks the real BCChatList under the "archived" filter.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
