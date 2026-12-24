// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Adding an account is an overlay on the signed-in app, not a replacement of
// it: the login route is pushed in add-account mode with its own title, a way
// back and a note that the current account stays. First-launch sign-in is
// unchanged. Also pinned here: the server field never keeps a trailing "/",
// a full Matrix ID in the login field fills the server field, and the account
// switcher is a dialog (not a bottom sheet) on a wide window.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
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

const _note =
    'Your current account stays signed in. Close this screen to go back to it.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mockBackend;
  late AccountManager accountManager;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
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
    accountManager = AccountManager();
    await accountManager.load();
    await accountManager.addAccount(
      userId: 'alice',
      homeserver: 'https://example.org',
    );
    await accountManager.addAccount(
      userId: 'bob',
      homeserver: 'https://example.org',
    );
    await Future.delayed(Duration.zero);
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    accountManager.disposeBackgroundSessionsForTest();
  });

  // The real login route (so the test follows whatever the app registers),
  // with a settings page as the screen the user comes from.
  GoRouter makeRouter() {
    final loginRoute = AppRoutes.routes.whereType<GoRoute>().firstWhere(
      (r) => r.path == '/bc/login',
    );
    return GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(body: BCUserSettings()),
        ),
        GoRoute(
          path: '/first',
          builder: (context, state) => TextButton(
            onPressed: () => context.go('/bc/login'),
            child: const Text('go'),
          ),
        ),
        loginRoute,
      ],
    );
  }

  Future<GoRouter> pumpApp(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = makeRouter();
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  final addAccountButton = find.widgetWithText(OutlinedButton, 'Add account');
  final appBarAddTitle = find.descendant(
    of: find.byType(AppBar),
    matching: find.text('Add account'),
  );

  testWidgets(
    'add-account button pushes the login route; Close returns to settings and the account stays',
    (tester) async {
      await pumpApp(tester, const Size(800, 6000));
      expect(find.byType(BCLogin), findsNothing);

      await tester.tap(addAccountButton);
      await tester.pumpAndSettle();

      expect(find.byType(BCLogin), findsOneWidget);
      expect(appBarAddTitle, findsOneWidget);
      expect(find.text(_note), findsOneWidget);
      expect(find.text('BareChat Login'), findsNothing);

      // A screen reader hears the button's name, not just its tooltip.
      final semantics = tester.ensureSemantics();
      expect(
        tester
            .getSemantics(find.byKey(LoginKeys.addAccountClose))
            .getSemanticsData()
            .label,
        contains('Close'),
      );
      semantics.dispose();

      // Close goes back to where the user was.
      await tester.tap(find.byKey(LoginKeys.addAccountClose));
      await tester.pumpAndSettle();

      expect(find.byType(BCLogin), findsNothing);
      expect(find.byType(BCUserSettings), findsOneWidget);
      expect(BareChatBackend().isLoggedIn, isTrue);
      expect(accountManager.accounts.map((a) => a.userId), ['alice', 'bob']);
    },
  );

  testWidgets(
    'first-launch login has the login title and no add-account note',
    (tester) async {
      final router = await pumpApp(tester, const Size(800, 1200));
      router.go('/bc/login');
      await tester.pumpAndSettle();

      expect(find.byType(BCLogin), findsOneWidget);
      expect(find.text('BareChat Login'), findsOneWidget);
      expect(appBarAddTitle, findsNothing);
      expect(find.text(_note), findsNothing);
      expect(find.byKey(LoginKeys.addAccountClose), findsNothing);
    },
  );

  testWidgets('a remembered server is prefilled without the trailing slash', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'barechat_last_homeserver': 'https://example.org/',
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byKey(LoginKeys.homeserver));
    expect(field.controller!.text, 'https://example.org');
  });

  testWidgets(
    'a full Matrix ID in the login field fills the server field, unless the server was edited',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCLogin(),
        ),
      );
      await tester.pumpAndSettle();
      String hs() => tester
          .widget<TextField>(find.byKey(LoginKeys.homeserver))
          .controller!
          .text;

      await tester.enterText(
        find.byKey(LoginKeys.username),
        '@bob:matrix.example.net',
      );
      await tester.pump();
      expect(hs(), 'matrix.example.net');

      // Once the user has typed in the server field, the Matrix ID stops
      // rewriting it.
      await tester.enterText(
        find.byKey(LoginKeys.homeserver),
        'https://mine.example',
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(LoginKeys.username),
        '@bob:other.example',
      );
      await tester.pump();
      expect(hs(), 'https://mine.example');
    },
  );

  testWidgets(
    'wide window: switcher is a dialog and settings buttons are capped; phone: bottom sheet',
    (tester) async {
      final switchBtn = find.widgetWithText(OutlinedButton, 'Switch account');

      await pumpApp(tester, const Size(1280, 6000));
      expect(tester.getSize(addAccountButton).width, lessThanOrEqualTo(600));
      await tester.tap(switchBtn);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('bob'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await pumpApp(tester, const Size(400, 6000));
      await tester.tap(switchBtn);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
    },
  );
}
