// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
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
    await initializeDateFormatting();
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

  BCRoom room(String id) => BCRoom(id, name: id);

  Widget chatList(List<BCRoom> rooms) {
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

  testWidgets('chat list scroll-to-top FAB is at least 48 logical px tall', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final rooms = List.generate(40, (i) => room('room-$i'));
    await tester.pumpWidget(chatList(rooms));
    await tester.pumpAndSettle();

    // Scroll down to reveal the FAB.
    final scrollable = find.byType(Scrollable).first;
    await tester.drag(scrollable, const Offset(0, -400));
    await tester.pumpAndSettle();

    final fab = findGlyph(BCIcons.chevU);
    expect(fab, findsOneWidget);
    final semantics = find.ancestor(of: fab, matching: find.byType(Semantics));
    // The outer Semantics node carries the tap target.
    final target = semantics.first;
    final size = tester.getSize(target);
    expect(
      size.height,
      greaterThanOrEqualTo(48.0),
      reason: 'FAB height ${size.height} < 48',
    );
    expect(
      size.width,
      greaterThanOrEqualTo(48.0),
      reason: 'FAB width ${size.width} < 48',
    );
  });
}
