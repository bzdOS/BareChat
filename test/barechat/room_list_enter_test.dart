// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  List<BCRoom> get rooms => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 1),
  ];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });
  setUp(() {
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(_Backend());
  });
  tearDown(() {
    BareChatBackend.disableTestMode();
    BareChatBackend.resetBackend();
  });

  testWidgets('Enter with a non-empty search opens the first filtered room', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = GoRouter(
      initialLocation: '/bc/rooms',
      routes: [
        GoRoute(
          path: '/bc/rooms',
          builder: (context, state) => BCChatList(
            rooms: [BCRoom('!r:localhost', name: 'Room', memberCount: 1)],
            isLoggedIn: true,
          ),
        ),
        GoRoute(
          path: '/bc/rooms/:id',
          builder: (context, state) => const Scaffold(body: Text('opened')),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));

    await tester.enterText(find.byType(TextField).first, 'Room');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('opened'), findsOneWidget);
  });

  testWidgets('Enter with an empty search does not navigate', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = GoRouter(
      initialLocation: '/bc/rooms',
      routes: [
        GoRoute(
          path: '/bc/rooms',
          builder: (context, state) => BCChatList(
            rooms: [BCRoom('!r:localhost', name: 'Room', memberCount: 1)],
            isLoggedIn: true,
          ),
        ),
        GoRoute(
          path: '/bc/rooms/:id',
          builder: (context, state) => const Scaffold(body: Text('opened')),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('opened'), findsNothing);
    expect(find.byType(BCChatList), findsOneWidget);
  });
}
