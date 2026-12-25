// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The folder entries of the chat list's "More filters" menu come in the order
// the core's chat-list state gives them (sorted, one entry per folder), not an
// order the screen decides.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/chat_list_state.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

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

  test('the state parser keeps the core order of the folder names', () {
    final s = ChatListState.fromJson({
      'state': {
        'folders': ['b', 'a'],
      },
    });
    expect(s.folders, ['b', 'a']);
    expect(ChatListState.empty.folders, isEmpty);
  });

  testWidgets('the folder menu lists the core\'s sorted folders once each', (
    tester,
  ) async {
    final rooms = [
      BCRoom('!a:x', name: 'A', latestEventTime: 1),
      BCRoom('!b:x', name: 'B', latestEventTime: 2),
      BCRoom('!c:x', name: 'C', latestEventTime: 3),
      BCRoom('!d:x', name: 'D', latestEventTime: 4),
    ];
    await AppState().setRoomFolder('!a:x', 'Zeta');
    await AppState().setRoomFolder('!b:x', 'Alpha');
    await AppState().setRoomFolder('!c:x', 'Mid');
    await AppState().setRoomFolder('!d:x', 'Alpha');
    addTearDown(() async {
      for (final id in ['!a:x', '!b:x', '!c:x', '!d:x']) {
        await AppState().setRoomFolder(id, null);
      }
    });
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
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
    await tester.tap(findGlyph(BCIcons.filter));
    await tester.pumpAndSettle();
    double top(String s) => tester.getTopLeft(find.text(s)).dy;
    expect(find.text('Alpha'), findsOneWidget);
    expect(top('Alpha'), lessThan(top('Mid')));
    expect(top('Mid'), lessThan(top('Zeta')));
  });
}
