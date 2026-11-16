// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Test for account-switch fix: when the switched-to account has no valid
// session, the app must navigate to the login form.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mockBackend;
  late AccountManager accountManager;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // Switching to an account whose store is fresh now resolves a real
    // at-rest key and fails when secure storage is unreachable; give the
    // test an in-memory secure storage so the switch reaches the login check.
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    // BCLogin reads the configured-servers setting on mount;
    // AppSettings.store is null until init() runs (same as
    // req_auth_033_registration_navigation_test's setup).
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

    accountManager = AccountManager();
    await accountManager.load();
    // bob first, alice second: addAccount makes the newest account
    // active, so the session under test starts on alice (the logged-in
    // mock) and the switch targets bob — the account with no session.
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

  // covers: account-switch fix
  group(
    'account-switch fix: tapping Switch account on logged-out account navigates to login',
    () {
      testWidgets(
        'taps Switch account, picks account without session, navigates to /bc/login',
        (tester) async {
          await pumpSettings(tester);

          // Verify we start on the settings page (not login)
          expect(find.text(L10nEn().settings), findsOneWidget);

          final bobIndex = accountManager.accounts.indexWhere(
            (a) => a.userId == 'bob',
          );
          expect(bobIndex, isNot(-1));

          // The "Switch account" button sits deep in the settings ListView —
          // scroll it into view, then tap it to open the account picker sheet.
          final switchButton = find.text(L10nEn().userSettingsSwitchAccount);
          await tester.scrollUntilVisible(
            switchButton,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(switchButton);
          await tester.pumpAndSettle();

          // Pick bob (no valid session) in the sheet.
          await tester.tap(find.text('bob'));
          // _switchAccount runs the switch asynchronously (switchTo re-inits
          // the backend, then the handler checks the session) — let it settle.
          await tester.pumpAndSettle();

          // After switching to bob (who has no valid session), should navigate to login
          expect(
            find.text(L10nEn().loginAppBarTitle),
            findsOneWidget,
            reason:
                'should navigate to login form when switching to account without valid session',
          );
        },
      );
    },
  );
}
