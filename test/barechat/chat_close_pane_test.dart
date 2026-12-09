// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Leaving an open chat goes through ONE function, closeChat. In the wide
// layout the chat sits in ShellFrame's right pane and the route stays
// /bc/rooms, so a bare context.go('/bc/rooms') left it on screen (measured on
// the Windows autobuild run 0dccbfcc: three exact-centre clicks on the back
// arrow, 2/2 input events each, chat stayed open).
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';

const _room = '!r:localhost';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().init();
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
  });

  Future<void> size(WidgetTester tester, Size s) async {
    tester.view.physicalSize = s;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }


  Future<ShellController> pumpPane(WidgetTester tester) async {
    await size(tester, const Size(1280, 720));
    final ctl = ShellController(initialRoomId: _room);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: ShellFrame(
          controller: ctl,
          chats: const Center(child: Text('LIST')),
          directory: const SizedBox(),
          settings: const SizedBox(),
        ),
      ),
    );
    await settle(tester);
    return ctl;
  }

  final header = find.byKey(ChatKeys.chatHeaderRoomName);
  final composer = find.byKey(ChatKeys.chatComposerField);

  group('wide pane', () {
    testWidgets('back arrow clears the pane and shows the empty state', (
      tester,
    ) async {
      final ctl = await pumpPane(tester);
      expect(find.byType(BCChatView), findsOneWidget);
      expect(header, findsWidgets);
      expect(composer, findsWidgets);

      await tester.tap(find.byTooltip('Back to rooms'));
      await settle(tester);

      expect(ctl.roomId.value, isNull);
      expect(find.byType(BCChatView), findsNothing);
      expect(header, findsNothing);
      expect(composer, findsNothing);
      expect(find.byKey(AppShellKeys.chatPaneEmpty), findsOneWidget);
      expect(ctl.paneActive, isTrue);
    });

    testWidgets('Esc in the composer (a second exit path) clears the pane', (
      tester,
    ) async {
      final ctl = await pumpPane(tester);
      await tester.tap(composer.first);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);

      expect(ctl.roomId.value, isNull);
      expect(header, findsNothing);
      expect(find.byKey(AppShellKeys.chatPaneEmpty), findsOneWidget);
    });
  });

  group('closeChat directly', () {
    testWidgets('in a pane it clears the room and never navigates', (
      tester,
    ) async {
      await size(tester, const Size(1280, 720));
      final ctl = ShellController(initialRoomId: 'x');
      late BuildContext inPane;
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (c, s) => ShellFrame(
              controller: ctl,
              chats: const SizedBox(),
              directory: const SizedBox(),
              settings: const SizedBox(),
              paneBuilder: (c, id) {
                inPane = c;
                return Text('PANE $id');
              },
            ),
          ),
          GoRoute(path: '/bc/rooms', builder: (c, s) => const Text('ROOMS')),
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
      expect(find.text('PANE x'), findsOneWidget);
      closeChat(inPane);
      await tester.pumpAndSettle();
      expect(ctl.roomId.value, isNull);
      expect(find.text('PANE x'), findsNothing);
      expect(find.text('ROOMS'), findsNothing);
    });

    testWidgets('on its own route it goes to /bc/rooms', (tester) async {
      late BuildContext inRoute;
      final router = GoRouter(
        initialLocation: '/bc/rooms/x',
        routes: [
          GoRoute(path: '/bc/rooms', builder: (c, s) => const Text('ROOMS')),
          GoRoute(
            path: '/bc/rooms/:id',
            builder: (c, s) {
              inRoute = c;
              return const Text('CHAT');
            },
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      closeChat(inRoute);
      await tester.pumpAndSettle();
      expect(find.text('ROOMS'), findsOneWidget);
      expect(find.text('CHAT'), findsNothing);
    });
  });

  group('narrow (phone) layout', () {
    testWidgets('back arrow navigates to /bc/rooms', (tester) async {
      await size(tester, const Size(420, 800));
      final router = GoRouter(
        initialLocation: '/bc/rooms/$_room',
        routes: [
          GoRoute(path: '/bc/rooms', builder: (c, s) => const Text('ROOMS')),
          GoRoute(
            path: '/bc/rooms/:id',
            builder: (c, s) => const BCChatView(roomId: _room),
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
      await settle(tester);
      expect(header, findsWidgets);
      await tester.tap(find.byTooltip('Back to rooms'));
      await settle(tester);
      expect(
        router.routeInformationProvider.value.uri.path,
        '/bc/rooms',
      );
      expect(find.text('ROOMS'), findsOneWidget);
      expect(header, findsNothing);
    });
  });
}
