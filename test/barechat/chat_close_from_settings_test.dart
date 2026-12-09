// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A room open in the wide pane, its settings pushed as a route above
// /bc/rooms (outside the pane's scope): leaving from there must not leave the
// room in the pane when the app lands back on /bc/rooms.
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

void main() {
  testWidgets('leaving from the settings route clears the pane room', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ctl = ShellController(initialRoomId: '!r:s');
    final router = GoRouter(
      initialLocation: '/bc/rooms',
      routes: [
        GoRoute(
          path: '/bc/rooms',
          pageBuilder: (c, s) => MaterialPage(
            child: ShellFrame(
              controller: ctl,
              chats: const SizedBox(),
              directory: const SizedBox(),
              settings: const SizedBox(),
              paneBuilder: (c, id) => TextButton(
                onPressed: () => c.push('/bc/rooms/$id/settings'),
                child: Text('CHAT $id'),
              ),
            ),
          ),
          routes: [
            GoRoute(
              path: ':roomid/settings',
              builder: (c, s) => TextButton(
                onPressed: () => closeChat(c),
                child: const Text('LEAVE'),
              ),
            ),
          ],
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
    await tester.tap(find.text('CHAT !r:s'));
    await tester.pumpAndSettle();
    expect(find.text('LEAVE'), findsOneWidget);

    await tester.tap(find.text('LEAVE'));
    await tester.pumpAndSettle();

    expect(router.routeInformationProvider.value.uri.path, '/bc/rooms');
    expect(find.text('LEAVE'), findsNothing);
    expect(find.text('CHAT !r:s'), findsNothing);
    expect(ctl.roomId.value, isNull);
  });
}
