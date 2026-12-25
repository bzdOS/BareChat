// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for the Sign out entry added to the account switcher dialog
// (chat_list) and the user_settings account switcher sheet. Verifies the
// item is present and that tapping it runs the full logout flow (confirm ->
// wipeStore -> logout -> navigate to /bc/login) against a fake backend.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'support/finders.g.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mockBackend;
  late AccountManager accountManager;
  late Directory tempDir;
  late String dbPath;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    FlutterSecureStoragePlatform.instance =
        TestFlutterSecureStoragePlatform(<String, String>{});
    tempDir = Directory.systemTemp.createTempSync('barechat_signout_');
    dbPath = '${tempDir.path}/barechat.db';

    BareChatBackend.enableTestMode();
    mockBackend = MockMatrixBackend();
    when(() => mockBackend.wipeStore(any())).thenAnswer((_) async {});
    when(() => mockBackend.logout()).thenAnswer((_) async {});
    when(() => mockBackend.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mockBackend.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    when(
      () => mockBackend.getOwnDisplayName(),
    ).thenAnswer((_) async => 'Alice');
    BareChatBackend.injectTestBackend(mockBackend);
    await BareChatBackend().init(dbPath: dbPath);
    mockBackend.fakeLogin('alice', 'https://example.org');

    accountManager = AccountManager();
    await accountManager.load();
    await accountManager.addAccount(
      userId: 'bob',
      homeserver: 'https://example.org',
    );
    await accountManager.addAccount(
      userId: 'alice',
      homeserver: 'https://example.org',
    );
    await Future.delayed(Duration.zero);
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    accountManager.disposeBackgroundSessionsForTest();
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = GoRouter(
      initialLocation: '/bc/settings',
      routes: [
        GoRoute(
          path: '/bc/settings',
          builder: (context, state) => const BCUserSettings(),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const BCLogin(),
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

  Future<void> pumpChatList(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = GoRouter(
      initialLocation: '/bc/rooms',
      routes: [
        GoRoute(
          path: '/bc/rooms',
          builder: (context, state) => const BCChatList(),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const BCLogin(),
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

  group('while the server is asked', () {
    for (final inSettings in [true, false]) {
      final screen = inSettings ? 'user_settings' : 'chat_list';
      testWidgets('$screen says that the sign-out is under way', (tester) async {
        final server = Completer<void>();
        when(() => mockBackend.logout()).thenAnswer((_) => server.future);
        if (inSettings) {
          await pumpSettings(tester);
          await tester.scrollUntilVisible(
              UserSettingsFinders.switchAccount, 200,
              scrollable: find.byType(Scrollable).first);
          await tester.pumpAndSettle();
          await tester.tap(UserSettingsFinders.switchAccount);
        } else {
          await pumpChatList(tester);
          await tester.tap(AccountSwitchFinders.accountSwitchOpen);
        }
        await tester.pumpAndSettle();
        await tester.tap(AccountSwitchFinders.accountSwitchLogout);
        await tester.pumpAndSettle();
        await tester.tap(DialogFinders.confirm);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        // Not noticeable yet: nothing is shown, but the app takes no tap.
        expect(DialogFinders.signingOut, findsNothing);
        if (!inSettings) {
          await tester.tap(AccountSwitchFinders.accountSwitchOpen,
              warnIfMissed: false);
          await tester.pump(const Duration(milliseconds: 50));
          expect(AccountSwitchFinders.accountSwitchLogout, findsNothing);
        }
        await tester.pump(const Duration(seconds: 1));

        expect(DialogFinders.signingOut, findsOneWidget);
        await tester.tapAt(const Offset(5, 5));
        await tester.pump(const Duration(seconds: 1));
        expect(DialogFinders.signingOut, findsOneWidget);

        server.complete();
        await tester.pumpAndSettle();
        expect(DialogFinders.signingOut, findsNothing);
        expect(LoginFinders.signIn, findsOneWidget);
      });
    }
  });

  testWidgets('a quick server: the sign-out note never shows', (tester) async {
    when(() => mockBackend.logout()).thenAnswer(
        (_) => Future<void>.delayed(const Duration(milliseconds: 200)));
    await pumpChatList(tester);
    await tester.tap(AccountSwitchFinders.accountSwitchOpen);
    await tester.pumpAndSettle();
    await tester.tap(AccountSwitchFinders.accountSwitchLogout);
    await tester.pumpAndSettle();
    await tester.tap(DialogFinders.confirm);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      expect(DialogFinders.signingOut, findsNothing);
    }
    await tester.pumpAndSettle();
    expect(LoginFinders.signIn, findsOneWidget);
  });

  group('account sign out: presence + tap path', () {
    testWidgets('user_settings account switcher sheet shows Sign out and '
        'runs logout flow', (tester) async {
      await pumpSettings(tester);

      // Open the account switcher sheet.
      final switchButton = find.text(L10nEn().userSettingsSwitchAccount);
      await tester.scrollUntilVisible(
        switchButton,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(switchButton);
      await tester.pumpAndSettle();

      // Presence: a Sign out entry exists in the sheet.
      expect(find.widgetWithText(ListTile, L10nEn().logout), findsOneWidget);

      // Tap it.
      await tester.tap(find.widgetWithText(ListTile, L10nEn().logout));
      await tester.pumpAndSettle();

      // Confirm dialog: tap the confirm button.
      await tester.tap(find.widgetWithText(FilledButton, L10nEn().logout));
      await tester.pumpAndSettle();

      // wipeStore + logout were invoked on the fake backend.
      verify(() => mockBackend.wipeStore(any())).called(1);
      verify(() => mockBackend.logout()).called(1);

      // Navigated to login.
      expect(find.text(L10nEn().loginAppBarTitle), findsOneWidget);
    });

    testWidgets('chat_list account switcher sheet shows Sign out and runs '
        'logout flow', (tester) async {
      await pumpChatList(tester);

      // Open the account switcher sheet via the swap icon.
      final switchButton = findGlyph(BCIcons.swapH);
      await tester.tap(switchButton);
      await tester.pumpAndSettle();

      // Presence: a Sign out entry exists in the sheet.
      expect(find.widgetWithText(ListTile, L10nEn().logout), findsOneWidget);

      // Tap it.
      await tester.tap(find.widgetWithText(ListTile, L10nEn().logout));
      await tester.pumpAndSettle();

      // Confirm dialog: tap the confirm button.
      await tester.tap(find.widgetWithText(FilledButton, L10nEn().logout));
      await tester.pumpAndSettle();

      verify(() => mockBackend.wipeStore(any())).called(1);
      verify(() => mockBackend.logout()).called(1);

      expect(find.text(L10nEn().loginAppBarTitle), findsOneWidget);
    });
  });
}
