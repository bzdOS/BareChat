// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A bridge posting 600 messages in 10 s into 14 rooms must leave the chat
// list calm: few rebuilds, one banner for the whole burst, no read receipt,
// and the final list exactly right. A single update still shows within 1 s.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  final List<BCRoom> firstBatch;
  int polls = 0;
  _Backend(this.firstBatch);
  @override
  int markReads = 0;
  @override
  Future<void> markRead(String roomId, String eventId) async => markReads++;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    return polls == 1 ? BCSyncResult('b1', rooms: firstBatch) : null;
  }

  @override
  bool get isLoggedIn => true;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _notify() =>
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    BareChatBackend().notifyListeners();

Future<_Backend> _mount(WidgetTester tester) async {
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
  await AppState().setRoomListFilter(BCChatFilter.all.name);
  final backend = _Backend([
    for (var i = 0; i < 14; i++) BCRoom('!r$i:l', name: 'Room $i'),
  ]);
  BareChatBackend.injectTestBackend(backend);
  addTearDown(BareChatBackend.resetBackend);
  final sub = BareChatBackend().onSync.listen((_) => _notify());
  addTearDown(sub.cancel);
  tester.view.physicalSize = const Size(400, 8000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, _) => const BCChatList()),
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
  await BareChatBackend().startSync(fromLogin: true);
  await tester.pump(const Duration(seconds: 2));
  await tester.pump(const Duration(seconds: 2));
  BareChatBackend().stopSync();
  await tester.pump(const Duration(seconds: 2));
  expect(BareChatBackend().rooms.length, 14);
  // Let the list record what it shows and the banner state settle.
  _notify();
  await tester.pump(const Duration(seconds: 6));
  return backend;
}

int _n = 0;
void _post(int room) {
  _n++;
  BareChatBackend().syncStoreForTest.merge([
    BCRoom(
      '!r$room:l',
      name: 'Room $room',
      notificationCount: _n,
      latestEventTime: 1000000 + _n,
      activityTime: 1000000 + _n,
      latestEvent: BCEvent(
        '\$e$_n',
        senderId: '@bridge:l',
        senderName: 'Bridge',
        body: 'msg $_n',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1000000 + _n,
      ),
    ),
  ]);
  _notify();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('600 updates over 14 rooms in 10 s keep the list calm', (
    tester,
  ) async {
    final backend = await _mount(tester);
    var builds = 0;
    final prev = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget is BCChatList) builds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = prev);

    final banners = <String>{};
    final lastBody = <int, String>{};
    // 600 updates, one every ~16.7 ms (about 60/s, twice the measured peak).
    for (var i = 0; i < 600; i++) {
      final room = (i * 5) % 14;
      _post(room);
      lastBody[room] = 'Bridge: msg $_n';
      await tester.pump(const Duration(microseconds: 16667));
      for (final w in tester.widgetList<SnackBar>(find.byType(SnackBar))) {
        banners.add((w.content as Text).data ?? '');
      }
    }
    // ignore: avoid_print
    print(
      'COUNT builds=$builds banners=${banners.length} '
      'markReads=${backend.markReads}',
    );
    expect(builds, lessThanOrEqualTo(15), reason: 'list rebuilds in 10 s');
    expect(
      banners.length,
      lessThanOrEqualTo(1),
      reason: 'one banner per burst',
    );
    expect(backend.markReads, 0);

    // The trailing apply shows the final state.
    await tester.pump(const Duration(seconds: 2));
    for (final e in lastBody.entries) {
      expect(
        find.text(lastBody[e.key]!),
        findsOneWidget,
        reason: 'latest preview of room ${e.key}',
      );
    }
    // Order is by activity: newest last-message first.
    final order = lastBody.entries.toList()
      ..sort(
        (a, b) => int.parse(
          b.value.split(' ').last,
        ).compareTo(int.parse(a.value.split(' ').last)),
      );
    final ys = [
      for (final e in order) tester.getTopLeft(find.text(e.value)).dy,
    ];
    for (var i = 1; i < ys.length; i++) {
      expect(ys[i], greaterThan(ys[i - 1]), reason: 'row order by activity');
    }
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('one single update shows within 1 s', (tester) async {
    await _mount(tester);
    _post(3);
    await tester.pump(const Duration(milliseconds: 100));
    // Second update lands inside the quiet window (trailing path).
    _post(4);
    final want = 'Bridge: msg $_n';
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.text(want), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('a storm into a muted room shows no banner', (tester) async {
    final backend = await _mount(tester);
    await AppState().setMuted('!r5:l', true);
    final banners = <String>{};
    for (var i = 0; i < 300; i++) {
      _post(5);
      await tester.pump(const Duration(milliseconds: 33));
      for (final w in tester.widgetList<SnackBar>(find.byType(SnackBar))) {
        banners.add((w.content as Text).data ?? '');
      }
    }
    // ignore: avoid_print
    print('COUNT muted banners=${banners.length} markReads=${backend.markReads}');
    expect(banners, isEmpty);
    expect(backend.markReads, 0);
    await tester.pump(const Duration(seconds: 6));
  });
}
