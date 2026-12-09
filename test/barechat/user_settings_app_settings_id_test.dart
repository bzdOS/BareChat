// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show UserSettingsKeys;
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;
  late AccountManager accountManager;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    BareChatBackend.enableTestMode();
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(() => mock.listCustomProfileFields())
        .thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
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

  testWidgets('App Settings button has key and semantics id and opens /bc/settings/app',
      (tester) async {
    tester.view.physicalSize = const Size(800, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final handle = tester.ensureSemantics();

    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (c, s) => const BCUserSettings()),
        GoRoute(
          path: '/bc/settings/app',
          builder: (c, s) => const Scaffold(body: Text('app settings screen')),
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

    final button = find.byKey(UserSettingsKeys.appSettings);
    expect(button, findsOneWidget);
    expect(
      find.semantics.byPredicate(
        (n) => n.identifier == 'user-settings.app-settings',
      ),
      findsOneWidget,
    );

    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('app settings screen'), findsOneWidget);
    handle.dispose();
  });
}
