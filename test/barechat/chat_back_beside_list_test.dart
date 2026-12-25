// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The header of an open chat drops its back button only when the room list
// really stands beside it. A wide window alone says nothing: a chat pushed
// over another page fills a tablet, and had no way out by button. The thread
// view names the day of its messages, as the timeline does.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/adaptive_chat_shell.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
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

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<GoRouter> pump(WidgetTester tester, Widget chat) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/chat',
      routes: [
        GoRoute(path: '/chat', builder: (c, s) => chat),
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
    await settle(tester);
    return router;
  }

  testWidgets('a wide window without the list keeps the back button', (
    tester,
  ) async {
    await pump(tester, const BCChatView(roomId: _room));
    await tester.tap(find.byTooltip('Back to rooms'));
    await settle(tester);
    expect(find.text('ROOMS'), findsOneWidget);
    expect(find.byType(BCChatView), findsNothing);
  });

  testWidgets('beside the list there is no back button', (tester) async {
    await pump(
      tester,
      const AdaptiveChatShell(
        forceSplit: true,
        sidebar: Text('LIST'),
        chat: BCChatView(roomId: _room),
      ),
    );
    expect(find.text('LIST'), findsOneWidget);
    expect(find.byType(BCChatView), findsOneWidget);
    expect(find.byTooltip('Back to rooms'), findsNothing);
  });
}
