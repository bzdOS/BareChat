// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-AUTH-032: in the settings page the add-account button is the first
// control of the account section, ahead of the manage-accounts caption. (The
// chat-list swap icon going straight to the add-account route is covered by
// chat_list_add_account_entry_test.dart.)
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
  final l10n = L10nEn();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    // BCLogin reads the configured-servers setting on mount; AppSettings
    // store is null until init() runs (same setup as
    // account_switch_navigates_to_login_test.dart).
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

  Widget app({required Widget Function(BuildContext, GoRouterState) home}) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: home),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const BCLogin(),
        ),
        GoRoute(
          path: '/bc/settings',
          builder: (context, state) => const BCUserSettings(),
        ),
      ],
    );
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  testWidgets(
    'settings with one account: add-account button is the first control of the account section, before the manage-accounts caption',
    (tester) async {
      tester.view.physicalSize = const Size(800, 6000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        app(home: (context, state) => const Scaffold(body: BCUserSettings())),
      );
      await tester.pumpAndSettle();

      final addAccountButton = find.widgetWithText(
        OutlinedButton,
        l10n.addAccount,
      );
      final manageCaption = find.text(l10n.userSettingsManageAccountsSessions);
      expect(addAccountButton, findsOneWidget);
      expect(manageCaption, findsOneWidget);

      // The button sits ABOVE the caption: the first control of the
      // account section, directly after the "Your accounts" header.
      final buttonTop = tester.getTopLeft(addAccountButton).dy;
      final captionTop = tester.getTopLeft(manageCaption).dy;
      expect(buttonTop, lessThan(captionTop));
    },
  );
}
