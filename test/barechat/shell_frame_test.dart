// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Design system 0.9 app shell (ShellFrame): three columns on a wide window,
// bottom tabs on a phone, both themes from the BCPalette tokens.
import 'package:barechat/barechat/ui/widgets/shell_nav.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'b3_chat_view_harness.dart';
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

  final rooms = List.generate(3, (i) => BCRoom('!r$i:s.org', name: 'Room $i'));

  late GoRouter router;

  Widget app({
    ThemeMode mode = ThemeMode.light,
    bool withSettings = true,
    VoidCallback? onNewChat,
  }) {
    final ctl = ShellController();
    router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => ShellFrame(
            controller: ctl,
            onNewChat: onNewChat,
            chats: BCChatList(rooms: rooms, isLoggedIn: true, shell: ctl),
            directory: const Center(child: Text('DIRECTORY BODY')),
            settings: withSettings
                ? const Center(child: Text('SETTINGS BODY'))
                : null,
            paneBuilder: (context, id) =>
                Center(child: Text('PANE $id', key: ValueKey('pane-$id'))),
          ),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) => const Text('PUSHED ROOM ROUTE'),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const Text('login'),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) => const Text('whatsnew'),
        ),
      ],
    );
    return MaterialApp.router(
      themeMode: mode,
      theme: ThemeData(extensions: const [BCTokens.light]),
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        extensions: const [BCTokens.dark],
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

  group('ShellFrame', () {
    // The window decides once: at 840..904 the rail takes 64 px, and the
    // remainder must not be tested against the breakpoint a second time.
    for (final width in [839.0, 840.0, 880.0, 904.0, 905.0]) {
      testWidgets('a window of $width keeps the chat list beside an open chat '
          'from the breakpoint on', (tester) async {
        await pumpAt(tester, Size(width, 800), app());
        final wide = width >= 840;
        expect(
          find.byKey(AppShellKeys.tabBar),
          wide ? findsNothing : findsOneWidget,
        );
        expect(find.byType(BCChatListItem), findsNWidgets(3));
        await tester.tap(find.byType(BCChatListItem).at(1));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('pane-!r1:s.org')),
          wide ? findsOneWidget : findsNothing,
        );
        expect(
          find.byType(BCChatListItem),
          wide ? findsNWidgets(3) : findsNothing,
        );
      });
    }

    testWidgets('(a) 1280x800: rail, list and pane side by side; a room opens '
        'in the pane without a route push', (tester) async {
      await pumpAt(tester, const Size(1280, 800), app());

      final rail = tester.getRect(find.byKey(AppShellKeys.rail));
      final list = tester.getRect(find.byType(BCChatList));
      final pane = tester.getRect(find.byKey(AppShellKeys.chatPane));
      expect(find.byKey(AppShellKeys.tabBar), findsNothing);
      expect(find.byKey(AppShellKeys.chatPaneEmpty), findsOneWidget);
      expect(rail.right, lessThanOrEqualTo(list.left));
      expect(list.right, lessThanOrEqualTo(pane.left));
      expect(pane.width, greaterThan(320));

      await tester.tap(find.text('Room 1'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('pane-!r1:s.org')), findsOneWidget);
      expect(find.byKey(AppShellKeys.chatPaneEmpty), findsNothing);
      expect(find.text('PUSHED ROOM ROUTE'), findsNothing);
      expect(router.routeInformationProvider.value.uri.path, '/');
      // Rail and list are still there next to the opened chat.
      expect(find.byKey(AppShellKeys.rail), findsOneWidget);
      expect(find.text('Room 2'), findsOneWidget);

      // A second room replaces the pane content in place.
      await tester.tap(find.text('Room 2'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pane-!r2:s.org')), findsOneWidget);
      expect(find.byKey(const ValueKey('pane-!r1:s.org')), findsNothing);
    });

    testWidgets('(b) 390x844: bottom tabs, switching a tab changes the body', (
      tester,
    ) async {
      await pumpAt(tester, const Size(390, 844), app());

      expect(find.byKey(AppShellKeys.tabBar), findsOneWidget);
      expect(find.byKey(AppShellKeys.rail), findsNothing);
      expect(find.byKey(AppShellKeys.chatPane), findsNothing);
      expect(find.byType(BCChatList), findsOneWidget);
      expect(find.text('SETTINGS BODY'), findsNothing);

      await tester.tap(find.byKey(AppShellKeys.tabSettings));
      await tester.pumpAndSettle();
      expect(find.text('SETTINGS BODY'), findsOneWidget);
      expect(find.byType(BCChatList), findsNothing);
      expect(find.byKey(AppShellKeys.tabBar), findsOneWidget);

      await tester.tap(find.byKey(AppShellKeys.tabDirectory));
      await tester.pumpAndSettle();
      expect(find.text('DIRECTORY BODY'), findsOneWidget);
      expect(find.text('SETTINGS BODY'), findsNothing);

      await tester.tap(find.byKey(AppShellKeys.tabChats));
      await tester.pumpAndSettle();
      expect(find.byType(BCChatList), findsOneWidget);
      expect(find.text('DIRECTORY BODY'), findsNothing);
    });

    testWidgets('narrow: tapping a room navigates by route, no pane', (
      tester,
    ) async {
      await pumpAt(tester, const Size(390, 844), app());
      await tester.tap(find.text('Room 1'));
      await tester.pumpAndSettle();
      expect(find.text('PUSHED ROOM ROUTE'), findsOneWidget);
    });

    testWidgets('wide: rail switches to another tab body', (tester) async {
      await pumpAt(tester, const Size(1280, 800), app());
      await tester.tap(find.byKey(AppShellKeys.railSettings));
      await tester.pumpAndSettle();
      expect(find.text('SETTINGS BODY'), findsOneWidget);
      expect(find.byType(BCChatList), findsNothing);
      expect(find.byKey(AppShellKeys.rail), findsOneWidget);
    });

    testWidgets('rail: selected destination has the accent highlight and is '
        'marked selected in semantics', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, const Size(1280, 800), app());
      Color? bgOf(Key k) {
        final box = find
            .descendant(of: find.byKey(k), matching: find.byType(DecoratedBox))
            .evaluate()
            .map((e) => (e.widget as DecoratedBox).decoration)
            .whereType<BoxDecoration>()
            .map((d) => d.color)
            .whereType<Color>()
            .firstOrNull;
        return box;
      }

      Color? iconOf(Key k) => tester
          .widget<BCIcon>(
            find.descendant(of: find.byKey(k), matching: find.byType(BCIcon)),
          )
          .color;
      // The merged node a screen reader (and a scenario) sees, found by its
      // identifier like a scenario would.
      bool selected(String id) {
        SemanticsNode? hit;
        void walk(SemanticsNode n) {
          if (n.identifier == id) hit = n;
          n.visitChildren((c) {
            walk(c);
            return true;
          });
        }

        walk(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
        expect(hit, isNotNull, reason: id);
        return hit!.getSemanticsData().hasFlag(SemanticsFlag.isSelected);
      }

      const p = BCTokens.light;
      expect(bgOf(AppShellKeys.railChats), p.accSoft);
      expect(iconOf(AppShellKeys.railChats), p.acc);
      expect(selected(AppShellIds.railChats), isTrue);
      expect(bgOf(AppShellKeys.railDirectory), Colors.transparent);
      expect(iconOf(AppShellKeys.railDirectory), p.ink3);
      expect(selected(AppShellIds.railDirectory), isFalse);

      await tester.tap(find.byKey(AppShellKeys.railDirectory));
      await tester.pumpAndSettle();
      expect(bgOf(AppShellKeys.railDirectory), p.accSoft);
      expect(selected(AppShellIds.railDirectory), isTrue);
      expect(selected(AppShellIds.railChats), isFalse);
      handle.dispose();
    });

    testWidgets('rail: new-chat button calls the action; avatar opens '
        'settings; neither exists on a phone', (tester) async {
      var taps = 0;
      await pumpAt(tester, const Size(1280, 800), app(onNewChat: () => taps++));
      final top = tester.getRect(find.byKey(AppShellKeys.railNewChat));
      final chats = tester.getRect(find.byKey(AppShellKeys.railChats));
      expect(top.bottom, lessThanOrEqualTo(chats.top));
      await tester.tap(find.byKey(AppShellKeys.railNewChat));
      await tester.pump();
      expect(taps, 1);

      expect(find.byKey(AppShellKeys.railAvatar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(AppShellKeys.railAvatar),
          matching: find.byType(BCAvatar),
        ),
        findsOneWidget,
      );
      // the account is on top, above everything the rail offers
      expect(
        tester.getRect(find.byKey(AppShellKeys.railAvatar)).bottom,
        lessThanOrEqualTo(top.top),
      );
      // the hub has a place of its own, named for a reader though not written
      expect(find.byKey(AppShellKeys.railHub), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ShellRail),
          matching: find.byType(Text),
        ),
        findsOneWidget, // the avatar's letter
      );
      await tester.tap(find.byKey(AppShellKeys.railAvatar));
      await tester.pumpAndSettle();
      expect(find.text('SETTINGS BODY'), findsOneWidget);

      await pumpAt(tester, const Size(390, 844), app(onNewChat: () => taps++));
      expect(find.byKey(AppShellKeys.railNewChat), findsNothing);
      expect(find.byKey(AppShellKeys.railAvatar), findsNothing);
    });

    testWidgets('(c) shell background is the token of the active theme', (
      tester,
    ) async {
      for (final size in const [Size(1280, 800), Size(390, 844)]) {
        await pumpAt(tester, size, app(mode: ThemeMode.light));
        Color bg() =>
            tester.widget<ColoredBox>(find.byKey(AppShellKeys.root)).color;
        expect(bg(), BCTokens.light.bg, reason: 'light @ $size');

        await pumpAt(tester, size, app(mode: ThemeMode.dark));
        expect(bg(), BCTokens.dark.bg, reason: 'dark @ $size');
      }
      expect(BCTokens.light.bg, isNot(BCTokens.dark.bg));
    });

    for (final c in const [
      (Size(390, 844), 'tab bar'),
      (Size(1280, 800), 'rail'),
    ]) {
      testWidgets('BCChatList on /bc/rooms hosts the shell itself: ${c.$2} at '
          '${c.$1}', (tester) async {
        BareChatBackend.injectTestBackend(B3ChatBackend());
        addTearDown(BareChatBackend.resetBackend);
        final r = GoRouter(
          initialLocation: '/bc/rooms',
          routes: [
            GoRoute(
              path: '/bc/rooms',
              builder: (context, state) => BCChatList(isLoggedIn: true),
            ),
            GoRoute(
              path: '/bc/login',
              builder: (context, state) => const Text('login'),
            ),
            GoRoute(
              path: '/bc/whatsnew',
              builder: (context, state) => const Text('whatsnew'),
            ),
          ],
        );
        tester.view.physicalSize = c.$1;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp.router(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            routerConfig: r,
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        final wide = c.$1.width > 840;
        expect(
          find.byKey(AppShellKeys.tabBar),
          wide ? findsNothing : findsOneWidget,
        );
        expect(
          find.byKey(AppShellKeys.rail),
          wide ? findsOneWidget : findsNothing,
        );
        expect(
          find.byKey(AppShellKeys.chatPaneEmpty),
          wide ? findsOneWidget : findsNothing,
        );
        // Unmount and stop the sync loop the list started so no timer is left.
        BareChatBackend().stopSync();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 3));
      });
    }
  });

  // the translations are loaded on demand, and not under a test's fake clock
  setUpAll(() async {
    for (final locale in const ['de', 'ru', 'en']) {
      await L10n.delegate.load(Locale(locale));
    }
  });

  // four tabs on the narrowest phone with large text, in the longest captions
  for (final locale in const ['de', 'ru', 'en']) {
    testWidgets('tab captions are whole at 320 px and large text ($locale)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(2),
            ),
            child: Scaffold(
              bottomNavigationBar: ShellTabBar(
                current: ShellTab.hub,
                onSelect: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final key in [
        AppShellKeys.tabChats,
        AppShellKeys.tabHub,
        AppShellKeys.tabDirectory,
        AppShellKeys.tabSettings,
      ]) {
        final tab = tester.getRect(find.byKey(key));
        final word = find.descendant(
          of: find.byKey(key),
          matching: find.byType(RichText),
        );
        final drawn = tester.getRect(word);
        expect(
          tester.renderObject<RenderParagraph>(word).didExceedMaxLines,
          isFalse,
        );
        expect(drawn.left, greaterThanOrEqualTo(tab.left));
        expect(drawn.right, lessThanOrEqualTo(tab.right));
        expect(drawn.bottom, lessThanOrEqualTo(tab.bottom));
      }
      expect(tester.takeException(), isNull);
    });
  }
}
