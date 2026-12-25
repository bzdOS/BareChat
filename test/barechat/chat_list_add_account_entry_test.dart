// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// #1766: the chat-list switch icon must lead somewhere useful. With one
// account it goes straight to the add-account route (same route the
// Settings button uses); with two the sheet offers Add account.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mockBackend;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    BareChatBackend.enableTestMode();
    mockBackend = MockMatrixBackend();
    mockBackend.fakeLogin('alice', 'https://example.org');
    BareChatBackend.injectTestBackend(mockBackend);
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    AccountManager().disposeBackgroundSessionsForTest();
  });

  Future<void> pumpWith(WidgetTester tester, List<String> users) async {
    await tester.runAsync(() async {
      final am = AccountManager();
      await am.load();
      for (final u in users) {
        await am.addAccount(userId: u, homeserver: 'https://example.org');
      }
    });
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => const BCChatList(rooms: [], isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (c, s) => const Scaffold(body: Text('fake login screen')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (c, s) => const Scaffold(body: Text('fake whatsnew screen')),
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
    await tester.pump(const Duration(milliseconds: 500));
  }

  Finder switchIcon() => findGlyph(BCIcons.swapH);

  testWidgets('one account: switch icon opens the add-account route', (
    tester,
  ) async {
    await pumpWith(tester, ['alice']);
    expect(AccountManager().accounts.length, 1);
    await tester.tap(switchIcon());
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('fake login screen'), findsOneWidget);
    expect(find.text('Add accounts in Settings'), findsNothing);
  });

  testWidgets('two accounts: the sheet has an Add account tile', (
    tester,
  ) async {
    await pumpWith(tester, ['alice', 'bob']);
    await tester.tap(switchIcon());
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    final tile = find.widgetWithText(ListTile, 'Add account');
    expect(tile, findsOneWidget);
    await tester.tap(tile);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('fake login screen'), findsOneWidget);
  });
}
