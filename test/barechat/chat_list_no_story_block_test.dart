// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// PROOF for the story-block removal: BCChatList must not render the dead
// StoriesBar ("Your story" 60px circle + plus) that sat between the search
// bar and the filter chips — stories aren't implemented in this client
// (storiesEnabled defaults off, StoriesBar renders nothing), so the block
// was dead wiring. The search bar and filter chips must stay in place.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/stories_bar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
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
    await BareChatBackend().init();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  Widget chatList() {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => BCChatList(
            rooms: [BCRoom('!a:s.org', name: 'Alpha Room')],
            isLoggedIn: true,
          ),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) =>
              const Scaffold(body: Text('fake login screen')),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) =>
              const Scaffold(body: Text('fake room screen')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) =>
              const Scaffold(body: Text('fake whatsnew screen')),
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
    'the dead "Your story" StoriesBar block is absent while the search bar '
    'and filter chips remain in place',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(chatList());
      await tester.pumpAndSettle();

      // Proof the block is gone: StoriesBar is no longer wired into the chat
      // list tree at all — not even as the empty SizedBox.shrink() it returned
      // when storiesEnabled was off.
      expect(find.byType(StoriesBar), findsNothing);

      // The search bar and the filter-chip row are still rendered, unchanged and
      // in place — they did not shift apart with the block removed.
      expect(
        find.byType(TextField),
        findsOneWidget,
        reason: 'the chat-list search bar must remain',
      );
      expect(
        find.byType(FilterChip),
        findsWidgets,
        reason: 'the chat-list filter chips must remain',
      );
    },
  );
}
