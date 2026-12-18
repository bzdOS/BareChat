// GENERATED — do not edit, run python3 scripts/gen_schema.py
//
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/finders.g.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting();
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('scenario logout-devices', (tester) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => BCChatList(
            rooms: [
              BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
            ],
            isLoggedIn: true,
          ),
        ),
        GoRoute(path: '/bc/login', builder: (context, state) => const BCLogin()),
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
    // step open-more-menu
    await tester.tap(ChatlistFinders.popupRoomOptionsByKey);
    await tester.pumpAndSettle();
    // step choose-logout-devices
    await tester.tap(ChatlistFinders.menuLogoutDevicesByKey);
    await tester.pumpAndSettle();
    // step expect-confirm-question
    expect(find.text(L10nEn().areYouSureYouWantToLogout), findsOneWidget);
    // step confirm-logout-devices
    await tester.tap(DialogFinders.confirm);
    await tester.pumpAndSettle();
    // step expect-login-screen
    expect(LoginFinders.signIn, findsOneWidget);
    handle.dispose();
  });
}
