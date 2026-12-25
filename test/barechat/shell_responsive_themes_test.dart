// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Design system 0.9 slice 2 (layout) acceptance: the wide window shows the
// three-column shell (navigation rail, room list, open chat pane) and the
// phone width shows the bottom tab bar with no rail, in BOTH light and dark
// palettes. The existing shell_rail_menu_and_selection_test.dart covers the
// new-chat menu and pane selection in the light theme only; this file locks
// the responsive structure and the light/dark token resolution.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/adaptive_chat_shell.dart';
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/barechat/ui/widgets/shell_nav.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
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

  final rooms = List.generate(
    3,
    (i) => BCRoom('!r$i:s.org', name: 'Room $i'),
  );

  Widget appFor(Brightness brightness) {
    final ctl = ShellController();
    final palette =
        brightness == Brightness.dark ? BCTokens.dark : BCTokens.light;
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => ShellFrame(
            controller: ctl,
            chats: BCChatList(rooms: rooms, isLoggedIn: true, shell: ctl),
            paneBuilder: (context, id) => Center(child: Text('PANE $id')),
          ),
        ),
      ],
    );
    return MaterialApp.router(
      theme: ThemeData(
        brightness: brightness,
        extensions: [palette],
      ),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  Future<void> pumpAt(WidgetTester tester, Size size, Widget w) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(w);
    await tester.pumpAndSettle();
  }

  for (final brightness in [Brightness.light, Brightness.dark]) {
    final tag = brightness == Brightness.dark ? 'dark' : 'light';
    final palette =
        brightness == Brightness.dark ? BCTokens.dark : BCTokens.light;

    testWidgets('$tag wide 1600: rail + list + pane (3 columns), no bottom '
        'tabs, $tag tokens', (tester) async {
      await pumpAt(tester, const Size(1600, 1000), appFor(brightness));

      expect(find.byType(ShellFrame), findsOneWidget);
      expect(find.byType(ShellRail), findsOneWidget);
      expect(find.byType(ShellTabBar), findsNothing);
      expect(find.byType(AdaptiveChatShell), findsOneWidget);
      expect(find.byType(BCChatList), findsOneWidget);
      expect(find.byKey(AppShellKeys.chatPane), findsOneWidget);

      final root = tester.widget<ColoredBox>(find.byKey(AppShellKeys.root));
      expect(root.color, palette.bg);

      final railMaterial = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(ShellRail),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(railMaterial.color, palette.bg1);
    });

    testWidgets('$tag narrow 390: bottom tab bar with 4 destinations, no '
        'rail, $tag tokens', (tester) async {
      await pumpAt(tester, const Size(390, 844), appFor(brightness));

      expect(find.byType(ShellFrame), findsOneWidget);
      expect(find.byType(ShellTabBar), findsOneWidget);
      expect(find.byType(ShellRail), findsNothing);
      expect(find.byType(BCChatList), findsOneWidget);
      expect(find.byKey(AppShellKeys.tabChats), findsOneWidget);
      expect(find.byKey(AppShellKeys.tabHub), findsOneWidget);
      expect(find.byKey(AppShellKeys.tabDirectory), findsOneWidget);
      expect(find.byKey(AppShellKeys.tabSettings), findsOneWidget);

      final root = tester.widget<ColoredBox>(find.byKey(AppShellKeys.root));
      expect(root.color, palette.bg);

      final tabMaterial = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(ShellTabBar),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(tabMaterial.color, palette.sur);
    });
  }

  testWidgets('light and dark palettes are distinct (both themes defined)',
      (tester) async {
    expect(BCTokens.light.bg, isNot(BCTokens.dark.bg));
    expect(BCTokens.light.bg1, isNot(BCTokens.dark.bg1));
    expect(BCTokens.light.sur, isNot(BCTokens.dark.sur));
  });
}
