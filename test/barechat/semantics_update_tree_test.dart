// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Every semantics update the framework sends after sign-in must be accepted by
// the engine's ui::AXTree: each node in an update must be reachable from the
// root afterwards. On Windows a violation makes the bridge log "<id> will not
// be in the tree and is not the new root", keep the old tree and reject all
// later updates, so screen readers and UIA see a stale skeleton.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'b3_chat_view_harness.dart';
import 'support/semantics_update_spy.dart';

SemanticsData? _dataByIdentifier(SemanticsNode n, String id) {
  final d = n.getSemanticsData();
  if (d.identifier == id) return d;
  SemanticsData? found;
  n.visitChildren((c) {
    found ??= _dataByIdentifier(c, id);
    return found == null;
  });
  return found;
}

void main() {
  final spy = SpyTestBinding.ensureInitialized();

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
    spy.model.violations.clear();
  });

  Widget app(List<BCRoom> rooms) {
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
          builder: (context, state) =>
              BCChatView(roomId: state.pathParameters['roomid']!),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid/settings',
          builder: (context, state) =>
              BCRoomSettings(roomId: state.pathParameters['roomid']!),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const Scaffold(body: Text('login')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) => const Scaffold(body: Text('whatsnew')),
        ),
      ],
    );
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  testWidgets('chat list and room-options popup keep the tree valid', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final handle = tester.ensureSemantics();
    final rooms = List.generate(
      5,
      (i) => BCRoom('!r$i:s.org', name: 'Room $i'),
    );
    await tester.pumpWidget(app(rooms));
    await tester.pumpAndSettle();
    final afterList = spy.recorded.length;

    final popup = find.byKey(ChatlistKeys.popupRoomOptions);
    await tester.tap(popup);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tap(popup);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    // ignore: avoid_print
    print('updates: list=$afterList total=${spy.recorded.length}');
    expect(
      spy.model.violations,
      isEmpty,
      reason: spy.model.violations.join('\n'),
    );
    // The merged button keeps the id, the name and the tap action on ONE node.
    for (final id in ['chatlist.popup-room-options', 'chatlist.more-filters']) {
      final d = _dataByIdentifier(
        tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
        id,
      );
      expect(d, isNotNull, reason: '$id: no node carries the identifier');
      expect(d!.hasAction(SemanticsAction.tap), isTrue, reason: '$id: no tap');
      expect(d.label, isNotEmpty, reason: '$id: no label');
    }
    handle.dispose();
  });

  testWidgets('sign-in to chat list, open a room, back: tree stays valid', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = [BCRoom('!r:localhost', name: 'Room', memberCount: 2)];
    await tester.pumpWidget(app(rooms));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Room').first);
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.byType(BCChatView), findsOneWidget);
    final router = GoRouter.of(tester.element(find.byType(BCChatView)));
    router.go('/');
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.byType(BCChatList), findsOneWidget);
    expect(
      spy.model.violations,
      isEmpty,
      reason: spy.model.violations.join('\n'),
    );
    handle.dispose();
  });

  Widget shellApp(List<BCRoom> rooms) {
    final ctl = ShellController();
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => ShellFrame(
            controller: ctl,
            chats: BCChatList(rooms: rooms, isLoggedIn: true, shell: ctl),
            directory: const Center(child: Text('directory')),
            settings: const Center(child: Text('settings')),
          ),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) =>
              BCChatView(roomId: state.pathParameters['roomid']!),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid/settings',
          builder: (context, state) =>
              BCRoomSettings(roomId: state.pathParameters['roomid']!),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const Scaffold(body: Text('login')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) => const Scaffold(body: Text('whatsnew')),
        ),
      ],
    );
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  testWidgets('app shell wide (rail, list, chat pane): tree stays valid', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = [BCRoom('!r:localhost', name: 'Room', memberCount: 2)];
    await tester.pumpWidget(shellApp(rooms));
    await tester.pumpAndSettle();
    expect(find.byKey(AppShellKeys.rail), findsOneWidget);
    await tester.tap(find.text('Room').first);
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.byType(BCChatView), findsOneWidget);
    await tester.tap(find.byKey(AppShellKeys.railSettings));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.tap(find.byKey(AppShellKeys.railChats));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(
      spy.model.violations,
      isEmpty,
      reason: spy.model.violations.join('\n'),
    );
    // The rail destinations are one node each: id, name, tap action.
    final root = tester
        .binding
        .renderViews
        .first
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!;
    for (final id in [AppShellIds.railChats, AppShellIds.railSettings]) {
      final d = _dataByIdentifier(root, id);
      expect(d, isNotNull, reason: '$id: no node carries the identifier');
      expect(d!.hasAction(SemanticsAction.tap), isTrue, reason: '$id: no tap');
      expect(d.label, isNotEmpty, reason: '$id: no label');
    }
    handle.dispose();
  });

  testWidgets('app shell narrow (bottom tabs): tree stays valid', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = [BCRoom('!r:localhost', name: 'Room', memberCount: 2)];
    await tester.pumpWidget(shellApp(rooms));
    await tester.pumpAndSettle();
    expect(find.byKey(AppShellKeys.tabBar), findsOneWidget);
    for (final tab in [
      AppShellKeys.tabDirectory,
      AppShellKeys.tabSettings,
      AppShellKeys.tabChats,
    ]) {
      await tester.tap(find.byKey(tab));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
    }
    expect(
      spy.model.violations,
      isEmpty,
      reason: spy.model.violations.join('\n'),
    );
    final root = tester
        .binding
        .renderViews
        .first
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!;
    for (final id in [
      AppShellIds.tabChats,
      AppShellIds.tabDirectory,
      AppShellIds.tabSettings,
    ]) {
      final d = _dataByIdentifier(root, id);
      expect(d, isNotNull, reason: '$id: no node carries the identifier');
      expect(d!.hasAction(SemanticsAction.tap), isTrue, reason: '$id: no tap');
      expect(d.label, isNotEmpty, reason: '$id: no label');
    }
    handle.dispose();
  });

  testWidgets('open chat, header opens room settings, scroll to bottom: tree '
      'stays valid', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = [BCRoom('!r:localhost', name: 'Room', memberCount: 2)];
    await tester.pumpWidget(app(rooms));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Room').first);
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.byType(BCChatView), findsOneWidget);
    await tester.tap(find.byTooltip('Open room settings'));
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.byType(BCRoomSettings), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await tester.drag(
        find.byType(Scrollable).last,
        const Offset(0, -600),
      );
      for (var j = 0; j < 5; j++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
    }
    await tester.fling(find.byType(Scrollable).last, const Offset(0, -3000), 3000);
    for (var j = 0; j < 10; j++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    // The case under test: unencrypted room, the enable button is on screen.
    expect(find.text('Enable encryption'), findsOneWidget);
    expect(
      _dataByIdentifier(
        tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
        RoomSettingsIds.enableEncryption,
      ),
      isNotNull,
    );
    // ignore: avoid_print
    print('updates: total=${spy.recorded.length} '
        'violations=${spy.model.violations}');
    expect(
      spy.model.violations,
      isEmpty,
      reason: spy.model.violations.join('\n'),
    );
    handle.dispose();
  });

  // Walks the framework tree from the root: child counts per depth, and the
  // node carrying [id] with its ancestor chain.
  SemanticsNode? findNode(SemanticsNode n, String id) {
    if (n.getSemanticsData().identifier == id) return n;
    SemanticsNode? found;
    n.visitChildren((c) {
      found ??= findNode(c, id);
      return found == null;
    });
    return found;
  }

  List<int> depthCounts(SemanticsNode root, int maxDepth) {
    final counts = List<int>.filled(maxDepth + 1, 0);
    void walk(SemanticsNode n, int d) {
      counts[d]++;
      if (d == maxDepth) return;
      n.visitChildren((c) {
        walk(c, d + 1);
        return true;
      });
    }

    walk(root, 0);
    return counts;
  }

  Future<void> roomSettingsInShell(
    WidgetTester tester, {
    required Size size,
    required int chatPumps,
    required String label,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = [BCRoom('!r:localhost', name: 'Room', memberCount: 2)];
    await tester.pumpWidget(shellApp(rooms));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Room').first);
    await tester.pump();
    for (var i = 0; i < chatPumps; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(BCChatView), findsOneWidget);
    await tester.tap(find.byTooltip('Open room settings'));
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(BCRoomSettings), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -600));
      for (var j = 0; j < 5; j++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    await tester.fling(
      find.byType(Scrollable).last,
      const Offset(0, -3000),
      3000,
    );
    for (var j = 0; j < 15; j++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Enable encryption'), findsOneWidget);
    final root = tester
        .binding
        .renderViews
        .first
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!;
    final counts = depthCounts(root, 4);
    final node = findNode(root, RoomSettingsIds.enableEncryption);
    // ignore: avoid_print
    print('$label: depth0..4 counts=$counts updates=${spy.recorded.length} '
        'violations=${spy.model.violations}');
    expect(
      spy.model.violations,
      isEmpty,
      reason: spy.model.violations.join('\n'),
    );
    expect(node, isNotNull, reason: 'enable button not reachable from root');
    for (SemanticsNode? a = node; a != null; a = a.parent) {
      expect(a.isInvisible, isFalse, reason: 'hidden ancestor ${a.id}');
      expect(a.rect.isEmpty, isFalse, reason: 'empty rect on ${a.id}');
    }
    handle.dispose();
  }

  testWidgets('wide shell 1280x672: header -> room settings -> scroll',
      (tester) async {
    await roomSettingsInShell(
      tester,
      size: const Size(1280, 672),
      chatPumps: 15,
      label: 'wide',
    );
  });

  testWidgets('narrow shell 400x800: header -> room settings -> scroll',
      (tester) async {
    await roomSettingsInShell(
      tester,
      size: const Size(400, 800),
      chatPumps: 15,
      label: 'narrow',
    );
  });

  testWidgets('wide shell: header tapped 100 ms after the chat opens',
      (tester) async {
    await roomSettingsInShell(
      tester,
      size: const Size(1280, 672),
      chatPumps: 1,
      label: 'wide-early',
    );
  });

  testWidgets('narrow shell: header tapped 100 ms after the chat opens',
      (tester) async {
    await roomSettingsInShell(
      tester,
      size: const Size(400, 800),
      chatPumps: 1,
      label: 'narrow-early',
    );
  });
}
