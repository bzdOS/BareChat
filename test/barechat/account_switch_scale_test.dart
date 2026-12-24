// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Switching to a large account (300 rooms, 30 spaces, no previews yet) reads
// and parses the room list once, tells the screens about the new data in a
// bounded number of events, and leaves the chat list listening to the new
// account's sync.
import 'dart:convert';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:barechat/barechat/ui/account_switch.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/account_switch_fixtures.dart';
import 'support/finders.g.dart';

const _spaces = 30;
const _rooms = 300;

/// Bob's account: [_spaces] spaces of 10 children each among [_rooms] rooms,
/// none with a preview, as a store read right after a switch returns them.
List<BCRoom> _bigAccount() => [
  for (var i = 0; i < _spaces; i++)
    BCRoom(
      '!s$i:x',
      name: 'Space $i',
      isSpace: true,
      latestEventTime: 1000 + i,
      spaceChildren: [for (var j = 0; j < 10; j++) '!r${i * 9 + j}:x'],
    ),
  for (var i = 0; i < _rooms - _spaces; i++)
    BCRoom('!r$i:x', name: 'Room $i', latestEventTime: 2000 + i),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SwitchCore core;
  var events = 0;
  void count() => events++;

  setUp(() async {
    core = SwitchCore(_bigAccount);
    await setUpSwitch(core);
  });

  tearDown(() {
    BareChatBackend().removeListener(count);
    tearDownSwitch();
  });

  /// Alice's chat list beside the spaces panel, then a switch to Bob through
  /// the screen's own account sheet.
  Future<void> switchToBob(WidgetTester tester) async {
    await tester.runAsync(() => addSwitchAccounts(core));
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Row(
            children: [
              SizedBox(width: 300, child: BCSpacesSidebar()),
              Expanded(child: BCChatList()),
            ],
          ),
        ),
        GoRoute(path: '/bc/rooms', builder: (_, _) => const BCChatList()),
        GoRoute(
          path: accountSwitchingRoute,
          builder: (_, _) => const BCAccountSwitching(),
        ),
        GoRoute(path: '/bc/rooms/:id', builder: (_, _) => const BCChatList()),
        GoRoute(path: '/bc/login', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/bc/whatsnew', builder: (_, _) => const SizedBox()),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pump(const Duration(seconds: 2));

    await tester.tap(AccountSwitchFinders.accountSwitchOpen);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    core.getRoomsCalls = 0;
    core.stateCalls = 0;
    events = 0;
    BareChatBackend().addListener(count);
    await tester.tap(AccountSwitchFinders.accountSwitchRows.first);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(core.user, switchBob);
    expect(BareChatBackend().rooms.length, _rooms);
    expect(
      BareChatBackend().rooms.where((r) => r.latestEvent == null),
      isEmpty,
      reason: 'every preview was filled',
    );
    // ignore: avoid_print
    print(
      'COUNT switch to $_rooms rooms (preview read '
      '${core.previewDelay.inMilliseconds} ms): getRooms=${core.getRoomsCalls} '
      'syncEvents=$events chatListStateNow=${core.stateCalls}',
    );
  }

  Future<void> stop(WidgetTester tester) async {
    BareChatBackend().stopSync();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  testWidgets('one switch: one room read, bounded events and state reads', (
    tester,
  ) async {
    await switchToBob(tester);
    expect(core.getRoomsCalls, 1, reason: 'rooms read and parsed once');
    expect(events, lessThanOrEqualTo(2), reason: 'sync events per switch');
    expect(
      core.stateCalls,
      lessThanOrEqualTo(5),
      reason: 'the restart-sort diagnostics ask the core nothing',
    );
    await stop(tester);
  });

  testWidgets('the switch and a room open are marked on the trace', (
    tester,
  ) async {
    List<String> marks() => [
      for (final line in PerfTrace.recentLines)
        if (jsonDecode(line) case {
          'k': 'app',
          'call': final String call,
        } when call.startsWith('account_switch') || call == 'room_open')
          call,
    ];
    final before = marks().length;
    await switchToBob(tester);
    tester
        .state<BCChatListController>(find.byType(BCChatList))
        .onChatTap(BareChatBackend().rooms.firstWhere((r) => !r.isSpace));
    await tester.pump(const Duration(seconds: 1));
    expect(marks().skip(before), [
      'account_switch_begin',
      'account_switch_end',
      'room_open',
    ]);
    await stop(tester);
  });

  testWidgets('slow preview reads are reported in windows, not per room', (
    tester,
  ) async {
    // 300 reads, 8 at a time, 50 ms each: about 1.9 s of hydration.
    core.previewDelay = const Duration(milliseconds: 50);
    await switchToBob(tester);
    expect(events, lessThanOrEqualTo(12), reason: 'one per 250 ms window');
    expect(core.stateCalls, lessThanOrEqualTo(30));
    await stop(tester);
  });

  testWidgets('after a switch the list follows the new account\'s sync', (
    tester,
  ) async {
    await switchToBob(tester);
    expect(ChatlistFinders.syncStatus, findsNothing);
    core.nextPoll = BCSyncResult('b1', rooms: const []);
    core.wake!();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      ChatlistFinders.syncStatus,
      findsOneWidget,
      reason: 'the answer of the new account\'s sync reaches the screen',
    );
    await stop(tester);
  });
}
