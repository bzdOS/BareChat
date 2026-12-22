// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-FIND-017: with the "Invites" filter on, once the last pending invite is
// gone (accepted, declined, auto-joined) the room list switches itself to
// "All" and saves that choice, instead of staying on an empty Invites view
// that hides the room the user just joined. Measured on the Android
// autobuild: header "Invites" and "Showing 0 of 2" right after an accept.
//
// Behaviour only, against the real BCChatList through its DI seam: the
// selected chip and the visible room tiles are read from the widget tree, the
// saved choice from AppState / SharedPreferences.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/settings_keys.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  });

  BCRoom joined(String id) =>
      BCRoom('!$id:s.org', name: id, membership: BCMembership.join);
  BCRoom invite(String id) =>
      BCRoom('!$id:s.org', name: id, membership: BCMembership.invite);

  late ValueNotifier<List<BCRoom>> roomsNotifier;

  Future<void> pumpList(WidgetTester tester, List<BCRoom> rooms) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    roomsNotifier = ValueNotifier(rooms);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => ValueListenableBuilder<List<BCRoom>>(
            valueListenable: roomsNotifier,
            builder: (context, list, _) =>
                BCChatList(rooms: list, isLoggedIn: true),
          ),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const Scaffold(body: Text('login')),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) => const Scaffold(body: Text('room')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) => const Scaffold(body: Text('whatsnew')),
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
  }

  Future<void> setRooms(WidgetTester tester, List<BCRoom> rooms) async {
    roomsNotifier.value = rooms;
    await tester.pumpAndSettle();
  }

  /// Labels of the currently selected filter chips.
  List<String> selectedChips(WidgetTester tester) => [
    for (final e in find.byType(FilterChip).evaluate())
      if ((e.widget as FilterChip).selected)
        tester
            .widgetList<Text>(
              find.descendant(
                of: find.byWidget(e.widget),
                matching: find.byType(Text),
              ),
            )
            .first
            .data!,
  ];

  void expectAllSelected(WidgetTester tester) {
    final sel = selectedChips(tester);
    expect(sel, hasLength(1));
    expect(sel.single, startsWith('All'));
  }

  /// Invites is not a chip any more (UX242: only All and Unread are chips,
  /// the rest live in the "More filters" menu), so a selected Invites shows
  /// as: no chip selected, and exactly one checked menu entry, "Invites...".
  Future<void> expectInvitesSelected(WidgetTester tester) async {
    expect(selectedChips(tester), isEmpty);
    await tester.tap(find.byKey(ChatlistKeys.moreFilters));
    await tester.pumpAndSettle();
    final checked = [
      for (final w in tester.widgetList<CheckedPopupMenuItem<Object>>(
        find.byType(CheckedPopupMenuItem<Object>),
      ))
        if (w.checked) w,
    ];
    expect(checked, hasLength(1));
    final label = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byWidget(checked.single),
            matching: find.byType(Text),
          ),
        )
        .first
        .data!;
    expect(label, startsWith('Invites'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(CheckedPopupMenuItem<Object>), findsNothing);
  }

  testWidgets('1: last invite accepted -> All selected, both rooms visible, '
      'pref saved', (tester) async {
    await AppState().setRoomListFilter(BCChatFilter.invites.name);
    await pumpList(tester, [invite('Inv'), joined('Mine')]);
    await expectInvitesSelected(tester);
    expect(find.text('Inv'), findsOneWidget);
    expect(find.text('Mine'), findsNothing);

    await setRooms(tester, [joined('Inv'), joined('Mine')]);
    expectAllSelected(tester);
    expect(find.text('Inv'), findsOneWidget);
    expect(find.text('Mine'), findsOneWidget);
    expect(AppState().roomListFilter, 'all');
  });

  testWidgets('2: last invite declined (room gone) -> All, pref saved', (
    tester,
  ) async {
    await AppState().setRoomListFilter(BCChatFilter.invites.name);
    await pumpList(tester, [invite('Inv'), joined('Mine')]);
    await expectInvitesSelected(tester);

    await setRooms(tester, [joined('Mine')]);
    expectAllSelected(tester);
    expect(find.text('Mine'), findsOneWidget);
    expect(AppState().roomListFilter, 'all');
  });

  testWidgets('3: two invites, one accepted -> Invites kept', (tester) async {
    await AppState().setRoomListFilter(BCChatFilter.invites.name);
    await pumpList(tester, [invite('A'), invite('B'), joined('Mine')]);
    await setRooms(tester, [joined('A'), invite('B'), joined('Mine')]);
    await expectInvitesSelected(tester);
    expect(find.text('B'), findsOneWidget);
    expect(find.text('Mine'), findsNothing);
    expect(AppState().roomListFilter, 'invites');
  });

  testWidgets('4: cold start on invites with no invites -> All, pref '
      'rewritten', (tester) async {
    await AppState().setRoomListFilter(BCChatFilter.invites.name);
    await pumpList(tester, [joined('Mine')]);
    expectAllSelected(tester);
    expect(find.text('Mine'), findsOneWidget);
    expect(AppState().roomListFilter, 'all');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PrefKeys.roomListFilter), 'all');
  });

  testWidgets('5: filter All, invite count 1->0 -> nothing changes, nothing '
      'saved', (tester) async {
    await pumpList(tester, [invite('Inv'), joined('Mine')]);
    var notified = 0;
    void onChange() => notified++;
    AppState().addListener(onChange);
    addTearDown(() => AppState().removeListener(onChange));
    await setRooms(tester, [joined('Inv'), joined('Mine')]);
    expectAllSelected(tester);
    expect(AppState().roomListFilter, 'all');
    expect(notified, 0);
  });

  testWidgets('6: after the drop, a new invite does not flip back to '
      'Invites', (tester) async {
    await AppState().setRoomListFilter(BCChatFilter.invites.name);
    await pumpList(tester, [invite('Inv'), joined('Mine')]);
    await setRooms(tester, [joined('Inv'), joined('Mine')]);
    expectAllSelected(tester);

    await setRooms(tester, [joined('Inv'), joined('Mine'), invite('New')]);
    expectAllSelected(tester);
    expect(find.text('Mine'), findsOneWidget);
    expect(AppState().roomListFilter, 'all');
  });

  testWidgets('7: user taps Invites at count 0 -> the empty view stays', (
    tester,
  ) async {
    await pumpList(tester, [joined('Mine')]);
    await tester.tap(find.byKey(ChatlistKeys.moreFilters));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<Object>, 'Invites'),
    );
    await tester.pumpAndSettle();
    await expectInvitesSelected(tester);
    await setRooms(tester, [joined('Mine'), joined('Other')]);
    await expectInvitesSelected(tester);
    expect(AppState().roomListFilter, 'invites');
  });
}
