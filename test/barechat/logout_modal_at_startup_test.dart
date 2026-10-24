// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-068: "Logout / Are you sure?" dialog appearing without a user
// action at cold start, and tapping a room after it does not navigate.
//
// Reproduces the defect reported in the triage: a clean start lands on the
// chat list, but the logout confirmation dialog is already visible, and a
// tap on a room does not navigate into it.
//
// This is a regression-test / reproduction-harness: the test asserts the
// NEGATIVE — that no logout dialog is present at startup and that tapping a
// room navigates — and is expected to FAIL (red) on the buggy commit and
// PASS (green) once the fix lands.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting();
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  /// Wraps BCChatList (via its DI seam) in a real GoRouter so that
  /// `onChatTap`'s `context.go('/bc/rooms/...')` actually re-routes.
  Widget chatListApp(List<BCRoom> rooms) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              BCChatList(rooms: rooms, isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) => const Scaffold(
            body: Center(child: Text('fake room screen')),
          ),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const Scaffold(
            body: Center(child: Text('fake login screen')),
          ),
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
    'REQ-CHAT-068: no logout dialog at startup; tapping a room navigates',
    (tester) async {
      // A single joined room so the list is non-empty and tappable.
      final room = BCRoom(
        '!test-room:localhost',
        name: 'Test Room',
        membership: BCMembership.join,
      );

      await tester.pumpWidget(chatListApp([room]));
      await tester.pumpAndSettle();

      // An ambient Escape must not open the logout dialog on top of the list.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // The logout confirmation dialog must NOT be visible with no user
      // action — it is only valid in direct response to a user initiating
      // logout.
      expect(find.text('Are you sure?'), findsNothing);
      expect(find.text('Logout'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);

      // Tapping the room row must navigate into it.
      await tester.tap(find.byKey(ValueKey('!test-room:localhost')));
      await tester.pumpAndSettle();

      expect(find.text('fake room screen'), findsOneWidget);
      // If the dialog had swallowed the tap, we'd still be on the chat list.
      expect(find.text('Test Room'), findsNothing);
    },
  );
}
