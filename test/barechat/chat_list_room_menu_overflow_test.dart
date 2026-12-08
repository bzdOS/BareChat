import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The long-press room menu and the shortcuts sheet are modal bottom sheets
// capped at 9/16 of the window height. On short windows their items must
// scroll instead of overflowing the Column.
void main() {
  final rooms = [
    for (var i = 0; i < 3; i++)
      BCRoom('!r$i:s.org', name: 'Room number $i', memberCount: 2),
  ];

  Future<void> openList(WidgetTester tester, Size size) async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await BareChatBackend().init();
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    BareChatBackend.resetBackend();
    await tester.pump(const Duration(seconds: 10));
  }

  for (final size in const [Size(1000, 700), Size(360, 640)]) {
    testWidgets('room menu scrolls, last item reachable at $size', (
      tester,
    ) async {
      await openList(tester, size);
      await tester.longPress(find.byKey(ChatlistKeys.roomTooltip('!r1:s.org')));
      await tester.pumpAndSettle();
      expect(find.text('Mute room'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final last = find.text('Archive');
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final box = tester.getRect(last);
      expect(
        (Offset.zero & size).contains(box.center),
        isTrue,
        reason: 'Archive must be scrolled into the window',
      );
      await tester.tap(last);
      await tester.pumpAndSettle();
      // Tapping closes the sheet: the item is only reachable if the tap hit.
      expect(find.text('Mute room'), findsNothing);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  }

  for (final size in const [Size(1000, 700), Size(360, 640)]) {
    testWidgets('shortcuts sheet has no overflow at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (c) => TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: c,
                builder: (_) => const ChatListShortcutsSheet(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Ctrl + F'), findsOneWidget);
      expect(find.text('Esc'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
