// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Wide shell: the rail's new-chat button opens the chat list's own menu, and
// the list column marks the room open in the pane (selected background and
// semantics); the phone layout marks nothing.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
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

  Future<void> pumpAt(WidgetTester tester, Size size, Widget w) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(w);
    await tester.pumpAndSettle();
  }

  Widget wrap(GoRouter r) => MaterialApp.router(
    theme: ThemeData(extensions: const [BCTokens.light]),
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    routerConfig: r,
  );

  testWidgets('(a) rail new-chat opens the chat list\'s own new-chat menu '
      '(join, new DM, new group), not the DM-only dialog', (tester) async {
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final r = GoRouter(
      initialLocation: '/bc/rooms',
      routes: [
        GoRoute(
          path: '/bc/rooms',
          builder: (context, state) => BCChatList(isLoggedIn: true),
        ),
        GoRoute(path: '/bc/login', builder: (_, _) => const Text('login')),
        GoRoute(path: '/bc/whatsnew', builder: (_, _) => const Text('whatsnew')),
      ],
    );
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(wrap(r));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byKey(ChatlistKeys.menuNewDm), findsNothing);
    await tester.tap(find.byKey(AppShellKeys.railNewChat));
    await tester.pump(const Duration(milliseconds: 500));

    final l10n = L10n.of(tester.element(find.byType(BCChatList)));
    expect(find.byKey(ChatlistKeys.menuJoinRoom), findsOneWidget);
    expect(find.byKey(ChatlistKeys.menuNewDm), findsOneWidget);
    expect(find.text(l10n.chatListJoinRoomMenuItem), findsOneWidget);
    expect(find.text(l10n.chatListNewDmMenuItem), findsOneWidget);
    expect(find.text(l10n.chatListNewGroupMenuItem), findsOneWidget);
    expect(find.byType(BCUserSearchDialog), findsNothing);

    BareChatBackend().stopSync();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 3));
  });

  group('open room is selected in the list column', () {
    final rooms = List.generate(
      3,
      (i) => BCRoom('!r$i:s.org', name: 'Room $i'),
    );

    Widget app() {
      final ctl = ShellController();
      final r = GoRouter(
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
      return wrap(r);
    }

    // The row's merged semantics node, found by its label like a scenario.
    bool selectedRow(WidgetTester tester, String name) {
      SemanticsNode? hit;
      void walk(SemanticsNode n) {
        if (n.label.startsWith(name)) hit = n;
        n.visitChildren((c) {
          walk(c);
          return true;
        });
      }

      walk(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
      expect(hit, isNotNull, reason: name);
      return hit!.getSemanticsData().hasFlag(SemanticsFlag.isSelected);
    }

    testWidgets('(b) wide: only the open room\'s row is selected and drawn '
        'on the palette\'s selected background', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, const Size(1600, 1000), app());
      for (final n in ['Room 0', 'Room 1', 'Room 2']) {
        expect(selectedRow(tester, n), isFalse, reason: 'before open $n');
      }
      await tester.tap(find.text('Room 1'));
      await tester.pumpAndSettle();
      expect(selectedRow(tester, 'Room 1'), isTrue);
      expect(selectedRow(tester, 'Room 0'), isFalse);
      expect(selectedRow(tester, 'Room 2'), isFalse);

      Color? bg(String name) {
        final d = tester
            .widget<AnimatedContainer>(
              find
                  .ancestor(
                    of: find.text(name),
                    matching: find.byKey(
                      ChatlistKeys.bcChatListItemHighlightContainer,
                    ),
                  )
                  .first,
            )
            .decoration;
        return d == null ? null : (d as BoxDecoration).color;
      }

      expect(bg('Room 1'), BCTokens.light.accSoft);
      expect(bg('Room 0'), isNull);

      await tester.tap(find.text('Room 2'));
      await tester.pumpAndSettle();
      expect(selectedRow(tester, 'Room 2'), isTrue);
      expect(selectedRow(tester, 'Room 1'), isFalse);
      handle.dispose();
    });

    /// The rows built by what [act] does, by the name of their room.
    Future<List<String>> rowsBuilt(
      WidgetTester tester,
      Future<void> Function() act,
    ) async {
      final built = <String>[];
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        final w = element.widget;
        if (w is BCChatListItem) built.add(w.room.displayName);
      };
      try {
        await act();
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      return built..sort();
    }

    testWidgets('(c) opening a room builds only the row that loses the '
        'selection and the one that gets it', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, const Size(1600, 1000), app());
      expect(find.bySemanticsIdentifier(ChatlistIds.roomRow), findsNWidgets(3));
      Future<void> open(int i) async {
        await tester.tap(find.byKey(ChatlistKeys.roomTooltip(rooms[i].id)));
        await tester.pumpAndSettle();
      }

      expect(await rowsBuilt(tester, () => open(1)), ['Room 1']);
      expect(await rowsBuilt(tester, () => open(2)), [
        'Room 1',
        'Room 2',
      ]);
      handle.dispose();
    });

    testWidgets('(c) room data that changes one room builds that row only', (
      tester,
    ) async {
      BareChatBackend.injectTestBackend(B3ChatBackend());
      addTearDown(BareChatBackend.resetBackend);
      await pumpAt(tester, const Size(1600, 1000), app());
      final before = rooms[0];
      addTearDown(() => rooms[0] = before);
      final built = await rowsBuilt(tester, () async {
        rooms[0] = BCRoom('!r0:s.org', name: 'Room 0', notificationCount: 3);
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        BareChatBackend().notifyListeners();
        await tester.pumpAndSettle();
      });
      expect(built, ['Room 0']);
    });

    testWidgets('(b) phone: no row is selected', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, const Size(390, 844), app());
      for (final n in ['Room 0', 'Room 1', 'Room 2']) {
        expect(selectedRow(tester, n), isFalse);
      }
      handle.dispose();
    });
  });
}
