// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Measured on a running client: the chat list opened EMPTY with one
// joined room. The persisted room-list filter was 'spaces'
// from an earlier session, the room is not a space, so the list showed
// "Showing 0 of 1" / "No spaces yet" — and taps on All/Direct/Groups did not
// move the filter: prefs stayed 'spaces' after every tap.
//
// This file pins the acceptance for the fix, against the REAL BCChatList
// through its DI seam, at the window size the win repro used (1280x720, where
// the chip row is a Wrap and every chip is on screen):
//  - with the persisted filter on 'spaces' and one joined room, the room IS
//    visible in the semantics tree — the list does not open on a filter
//    whose subject the account has none of — while the preference itself
//    stays 'spaces' (REQ-ROOM-028);
//  - with a space actually in the account, the spaces view is kept;
//  - tapping All really persists 'all' and the room appears in the
//    semantics tree;
//  - tapping Direct really persists 'direct' and the room stays;
//  - tapping Groups really persists 'groups' and the room leaves the list.
//
// Both tap paths are pinned, because the win client was driven through the
// semantics tree: a pointer tap (hit test) and a SemanticsAction.tap on the
// chip's own node must both reach onSelected. A chip whose label sits on a
// different node than its tap action passes the first and fails the second.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/settings_keys.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatlistKeys;
import 'support/semantics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Same harness ordering as chat_list_di_seam_test.dart: prefs mock and
    // PackageInfo mock BEFORE BareChatBackend().init() (the backend init
    // transitively touches SharedPreferences and hangs without the mock),
    // and whats_new_seen_version pinned so _maybeShowWhatsNew does not push
    // the whatsnew route out from under the tests.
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

  BCRoom room(String id, {String? name, bool isDirectChat = false}) =>
      BCRoom(id, name: name ?? id, isDirectChat: isDirectChat);

  Widget chatListOf(List<BCRoom> rooms) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              BCChatList(rooms: rooms, isLoggedIn: true),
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

  Future<void> pumpChatList(WidgetTester tester, List<BCRoom> rooms) async {
    // 1280x720: the win repro window, where the chip row is a Wrap (both
    // dimensions >= 600) and no chip is clipped or scrolled off to the side.
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(chatListOf(rooms));
    await tester.pumpAndSettle();
  }

  /// The stuck state: an earlier session left the persisted filter on
  /// 'spaces'; the account has one joined room that is not a space.
  Future<void> pumpStuckList(WidgetTester tester) async {
    await AppState().setRoomListFilter(BCChatFilter.spaces.name);
    await pumpChatList(tester, [
      room('!a:s.org', name: 'Alpha DM', isDirectChat: true),
    ]);
  }

  /// Taps a filter chip the way the win client was driven: a
  /// SemanticsAction.tap on the chip's own semantics node, found by its
  /// visible label. Returns false when no node with that label exists.
  Future<bool> tapChipBySemantics(WidgetTester tester, String label) async {
    final finder = find.widgetWithText(FilterChip, label);
    if (finder.evaluate().isEmpty) return false;
    final node = tester.getSemantics(finder);
    semanticsOwnerOf(tester).performAction(node.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    return true;
  }

  // Direct/Groups live in the "More filters" menu (UX242 filter row): open it
  // by pointer, then tap the item.
  Future<void> tapMenuItemByPointer(WidgetTester tester, String label) async {
    await tester.tap(find.byKey(ChatlistKeys.moreFilters));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<Object>, label));
    await tester.pumpAndSettle();
  }

  // Same, by semantics tap on the button and then on the item.
  Future<bool> tapMenuItemBySemantics(WidgetTester tester, String label) async {
    final owner = semanticsOwnerOf(tester);
    owner.performAction(
      tester
          .getSemantics(
            find.descendant(
              of: find.byKey(ChatlistKeys.moreFilters),
              matching: find.byType(IconButton),
            ),
          )
          .id,
      SemanticsAction.tap,
    );
    await tester.pumpAndSettle();
    final finder = find.widgetWithText(CheckedPopupMenuItem<Object>, label);
    if (finder.evaluate().isEmpty) return false;
    owner.performAction(tester.getSemantics(finder).id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    return true;
  }

  group('a persisted spaces filter must not strand the room list', () {
    testWidgets(
      'prefs filter=spaces with no spaces in the account: the room is listed, the preference is preserved',
      (tester) async {
        final handle = tester.ensureSemantics();
        await pumpStuckList(tester);
        // The fix: the list does not open on a filter whose subject the account
        // has none of — the joined room is visible in the semantics tree.
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsOneWidget);
        // The preference itself is legitimate user state (REQ-ROOM-028) and is
        // NOT overwritten: it still says 'spaces', so the moment a space
        // exists the spaces view is what the user gets.
        expect(
          (await SharedPreferences.getInstance()).getString(
            PrefKeys.roomListFilter,
          ),
          'spaces',
        );
        handle.dispose();
      },
    );

    testWidgets(
      'prefs filter=spaces WITH a space in the account: the spaces view is kept',
      (tester) async {
        final handle = tester.ensureSemantics();
        await AppState().setRoomListFilter(BCChatFilter.spaces.name);
        await pumpChatList(tester, [
          BCRoom('!s:s.org', name: 'Space One', isSpace: true),
          room('!a:s.org', name: 'Alpha DM', isDirectChat: true),
        ]);
        // A space exists, so the filter is not vacuous: the spaces view shows
        // the space and keeps the non-space room out of it.
        expect(find.bySemanticsLabel(RegExp('Space One')), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsNothing);
        handle.dispose();
      },
    );

    testWidgets(
      'pointer taps on Direct/Groups/All change prefs and the list reacts',
      (tester) async {
        await pumpStuckList(tester);
        final prefs = await SharedPreferences.getInstance();
        // The preference is still 'spaces' — the fallback is view-only — but
        // the view is on All, so the room is listed.
        expect(prefs.getString(PrefKeys.roomListFilter), 'spaces');
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsOneWidget);

        await tapMenuItemByPointer(tester, 'Direct (1)');
        expect(prefs.getString(PrefKeys.roomListFilter), 'direct');
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsOneWidget);

        await tapMenuItemByPointer(tester, 'Groups');
        expect(prefs.getString(PrefKeys.roomListFilter), 'groups');
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsNothing);

        await tester.tap(find.widgetWithText(FilterChip, 'All'));
        await tester.pumpAndSettle();
        expect(prefs.getString(PrefKeys.roomListFilter), 'all');
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsOneWidget);
      },
    );

    testWidgets(
      'semantics taps on Direct/Groups/All change prefs and the list reacts',
      (tester) async {
        final handle = tester.ensureSemantics();
        await pumpStuckList(tester);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString(PrefKeys.roomListFilter), 'spaces');
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsOneWidget);

        expect(
          await tapMenuItemBySemantics(tester, 'Direct (1)'),
          isTrue,
          reason: 'the Direct menu item must be addressable by its label',
        );
        expect(prefs.getString(PrefKeys.roomListFilter), 'direct');
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsOneWidget);

        expect(
          await tapMenuItemBySemantics(tester, 'Groups'),
          isTrue,
          reason: 'the Groups menu item must be addressable by its label',
        );
        expect(prefs.getString(PrefKeys.roomListFilter), 'groups');
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsNothing);

        expect(
          await tapChipBySemantics(tester, 'All'),
          isTrue,
          reason: 'the All chip must be addressable by its label',
        );
        expect(prefs.getString(PrefKeys.roomListFilter), 'all');
        expect(find.bySemanticsLabel(RegExp('Alpha DM')), findsOneWidget);
        handle.dispose();
      },
    );
  });
}
