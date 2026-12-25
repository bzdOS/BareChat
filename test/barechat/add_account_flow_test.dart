// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The add-account flow from the chat list and from Settings, at a phone width
// and at a desktop window (1280x720): the real login route opens in add mode
// (title, note, Close), Close returns to the screen the user came from with
// the current account still active, and the account switcher is a dialog on a
// wide window and a bottom sheet on a phone.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

const _note =
    'Your current account stays signed in. Close this screen to go back to it.';
const _phone = Size(400, 800);
const _desktop = Size(1280, 720);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mockBackend;

  Future<void> setUpAccounts(List<String> users) async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    BareChatBackend.enableTestMode();
    mockBackend = MockMatrixBackend();
    mockBackend.fakeLogin('alice', 'https://example.org');
    when(() => mockBackend.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mockBackend.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    when(
      () => mockBackend.getOwnDisplayName(),
    ).thenAnswer((_) async => 'Alice');
    BareChatBackend.injectTestBackend(mockBackend);
    final am = AccountManager();
    await am.load();
    for (final u in users) {
      await am.addAccount(userId: u, homeserver: 'https://example.org');
    }
  }

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    AccountManager().disposeBackgroundSessionsForTest();
  });

  Future<void> pumpApp(
    WidgetTester tester,
    Size size,
    Widget home,
    List<String> users,
  ) async {
    await tester.runAsync(() => setUpAccounts(users));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final loginRoute = AppRoutes.routes.whereType<GoRoute>().firstWhere(
      (r) => r.path == '/bc/login',
    );
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (c, s) => home),
        loginRoute,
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
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> expectAddModeThenClose(
    WidgetTester tester,
    Type origin,
  ) async {
    expect(find.byType(BCLogin), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Add account'),
      ),
      findsOneWidget,
    );
    expect(find.text(_note), findsOneWidget);
    expect(find.text('BareChat Login'), findsNothing);
    await tester.tap(find.byKey(LoginKeys.addAccountClose));
    await tester.pumpAndSettle();
    expect(find.byType(BCLogin), findsNothing);
    expect(find.byType(origin), findsOneWidget);
    expect(BareChatBackend().isLoggedIn, isTrue);
    expect(AccountManager().accounts.map((a) => a.userId), ['alice']);
  }

  for (final size in [_phone, _desktop]) {
    final label = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('$label: chat list -> add account -> Close returns', (
      tester,
    ) async {
      await pumpApp(
        tester,
        size,
        const BCChatList(rooms: [], isLoggedIn: true),
        ['alice'],
      );
      // One account: the header icon goes straight to add-account.
      await tester.tap(findGlyph(BCIcons.swapH));
      await tester.pumpAndSettle();
      await expectAddModeThenClose(tester, BCChatList);
    });

    testWidgets('$label: Settings -> Add account -> Close returns', (
      tester,
    ) async {
      await pumpApp(
        tester,
        Size(size.width, 6000),
        const Scaffold(body: BCUserSettings()),
        ['alice'],
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Add account'));
      await tester.pumpAndSettle();
      await expectAddModeThenClose(tester, BCUserSettings);
    });
  }

  testWidgets('chat list switcher: dialog at 1280x720', (tester) async {
    await pumpApp(
      tester,
      _desktop,
      const BCChatList(rooms: [], isLoggedIn: true),
      ['alice', 'bob'],
    );
    await tester.tap(findGlyph(BCIcons.swapH));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('bob'), findsOneWidget);
  });

  testWidgets('chat list switcher: bottom sheet at 400x800', (tester) async {
    await pumpApp(
      tester,
      _phone,
      const BCChatList(rooms: [], isLoggedIn: true),
      ['alice', 'bob'],
    );
    await tester.tap(findGlyph(BCIcons.swapH));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('re-login prefills the server without a trailing slash', (
    tester,
  ) async {
    await pumpApp(
      tester,
      _desktop,
      const BCChatList(rooms: [], isLoggedIn: true),
      ['alice'],
    );
    SharedPreferences.setMockInitialValues({
      'barechat_last_homeserver': 'https://example.org//',
    });
    await tester.tap(findGlyph(BCIcons.swapH));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byKey(LoginKeys.homeserver));
    expect(field.controller!.text, 'https://example.org');
  });
}
