// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The load measurement counts how often the chat list changes the order of its
// rows. The count-only line must appear when rows really change place and only
// then.
import 'dart:convert';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<int> _reorders() => [
  for (final line in PerfTrace.recentLines)
    if (jsonDecode(line) case {'call': 'chatlist-row-reorder', 'n': final int n}) n,
];

BCRoom _room(String id, int activity) =>
    BCRoom(id, name: id, latestEventTime: activity);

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
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  test('moved rows are counted among the rooms both orders show', () {
    const count = BCChatListState.movedRows;
    expect(count(['a', 'b', 'c'], ['a', 'b', 'c']), 0);
    expect(count(['a', 'b', 'c'], ['c', 'a', 'b']), 3);
    expect(count(['a', 'b'], ['new', 'a', 'b']), 0);
    expect(count(['a', 'gone', 'b'], ['b', 'a']), 2);
    expect(count(const [], ['a']), 0);
  });

  testWidgets('a changed order is traced, the same order is not', (
    tester,
  ) async {
    final rooms = ValueNotifier([_room('!a:l', 2000), _room('!b:l', 1000)]);
    addTearDown(rooms.dispose);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => ValueListenableBuilder(
            valueListenable: rooms,
            builder: (_, value, _) =>
                BCChatList(rooms: value, isLoggedIn: true),
          ),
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
    final before = _reorders().length;

    // New activity that keeps the order.
    rooms.value = [_room('!a:l', 3000), _room('!b:l', 1000)];
    await tester.pumpAndSettle();
    expect(_reorders().length, before);

    // The second room overtakes the first one.
    rooms.value = [_room('!a:l', 3000), _room('!b:l', 4000)];
    await tester.pumpAndSettle();
    expect(_reorders().sublist(before), [2]);

    // Messages keep arriving: the rows stay put until the pause is over, then
    // take the newest order once.
    rooms.value = [_room('!a:l', 5000), _room('!b:l', 4000)];
    await tester.pump(const Duration(milliseconds: 300));
    rooms.value = [_room('!a:l', 5000), _room('!b:l', 6000)];
    await tester.pump(const Duration(milliseconds: 300));
    rooms.value = [_room('!a:l', 7000), _room('!b:l', 6000)];
    await tester.pump(const Duration(milliseconds: 300));
    expect(_reorders().sublist(before), [2]);
    await tester.pump(BCChatListState.dataMaxWait);
    await tester.pumpAndSettle();
    expect(_reorders().sublist(before), [2, 2]);
    await tester.pump(BCChatListState.dataMaxWait);
  });
}
