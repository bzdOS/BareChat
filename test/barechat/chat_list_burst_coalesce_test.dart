// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A server that posts bursts of messages makes the backend notify its
// listeners hundreds of times a minute. The chat list must coalesce those
// into a few rebuilds per second, apply the first notification after a quiet
// period at once, and always apply the last one.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/finders.g.dart';

class _Backend implements MatrixBackend {
  final List<BCRoom> firstBatch;
  int polls = 0;
  _Backend(this.firstBatch);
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('burst of backend notifications is coalesced', (tester) async {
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
      for (var i = 0; i < 20; i++) BCRoom('!r$i:l', name: 'Room $i'),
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
    await tester.pumpWidget(MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ));
    await BareChatBackend().startSync(fromLogin: true);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
    expect(BareChatBackend().rooms.length, 20);

    var builds = 0;
    final prev = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget is BCChatList) builds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = prev);

    // Settle once so the list has recorded what it shows.
    _notify();
    await tester.pump(const Duration(milliseconds: 400));
    builds = 0;
    // Notifications that change nothing visible rebuild nothing.
    for (var i = 0; i < 20; i++) {
      _notify();
      await tester.pump(const Duration(milliseconds: 30));
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(builds, 0, reason: 'unchanged data must not rebuild the list');

    var n = 0;
    void change() {
      n++;
      final i = n % 15;
      BareChatBackend().syncStoreForTest.merge([
        BCRoom('!r$i:l', name: 'Room $i v$n', notificationCount: n),
      ]);
      _notify();
    }

    // First notification after quiet applies within one frame window.
    await tester.pump(const Duration(seconds: 2));
    change();
    await tester.pump(const Duration(milliseconds: 20));
    expect(builds, greaterThanOrEqualTo(1),
        reason: 'first notification after quiet must not be delayed');

    // 200 notifications over 2 s (10 ms apart).
    builds = 0;
    for (var i = 0; i < 200; i++) {
      change();
      await tester.pump(const Duration(milliseconds: 10));
    }
    // ignore: avoid_print
    print('COUNT rebuilds during 200 notifications/2s: $builds');
    expect(builds, lessThanOrEqualTo(10),
        reason: 'at most ~4 rebuilds per second');

    // The last notification of a burst is never dropped.
    await tester.pump(const Duration(milliseconds: 400));
    builds = 0;
    change();
    change();
    change();
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 400));
    expect(builds, greaterThanOrEqualTo(1));
    // Final state is exactly the latest data.
    final names = tester
        .widgetList<Text>(ChatlistFinders.roomNameByKey)
        .map((w) => w.data ?? w.textSpan?.toPlainText())
        .toList();
    expect(names, contains('Room ${n % 15} v$n'));
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('пункт 3: превью с счётчиком повторов тела одного отправителя', (tester) async {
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
    final backend = _Backend([]);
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
    await tester.pumpWidget(MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ));
    await BareChatBackend().startSync(fromLogin: true);
    await tester.pump(const Duration(seconds: 2));
    BareChatBackend().syncStoreForTest.merge([
      BCRoom(
        '!r:dup:l',
        name: 'Dup',
        isDirectChat: true,
        latestEvent: BCEvent(
          'e1',
          senderId: '@b:l',
          body: 'Hi',
          eventType: 'm.room.message',
          messageType: 'm.text',
          originServerTs: 1000,
        ),
        newEvents: List.generate(
          5,
          (i) => BCEvent(
            'e$i',
            senderId: '@b:l',
            body: 'Hi',
            eventType: 'm.room.message',
            messageType: 'm.text',
            originServerTs: 1000 + i,
          ),
        ),
      ),
    ]);
    _notify();
    await tester.pump(const Duration(seconds: 2));
    // Превью — тело одного тела один раз со счётчиком повторов.
    final previews = tester
        .widgetList<Text>(ChatlistFinders.roomPreviewByKey)
        .map((w) => w.data ?? '')
        .toList();
    expect(previews, contains('Hi (×5)'));
    // One more of the same on the next tick: the count goes on.
    BareChatBackend().syncStoreForTest.consumeDeltas();
    final again = BCEvent(
      'e9',
      senderId: '@b:l',
      body: 'Hi',
      eventType: 'm.room.message',
      messageType: 'm.text',
      originServerTs: 2000,
    );
    BareChatBackend().syncStoreForTest.merge([
      BCRoom(
        '!r:dup:l',
        name: 'Dup',
        isDirectChat: true,
        latestEvent: again,
        newEvents: [again],
      ),
    ]);
    _notify();
    await tester.pump(const Duration(seconds: 2));
    expect(
      tester
          .widgetList<Text>(ChatlistFinders.roomPreviewByKey)
          .map((w) => w.data ?? ''),
      contains('Hi (×6)'),
    );
    await tester.pump(const Duration(seconds: 2));
    BareChatBackend().stopSync();
  });

  test('a repeat counts across sync ticks and survives an unrelated one', () {
    BCEvent ev(String id, {String body = 'Hi', String type = 'm.notice'}) =>
        BCEvent(
          id,
          senderId: '@b:l',
          body: body,
          eventType: 'm.room.message',
          messageType: type,
          originServerTs: 1000,
        );
    BCRoom tick(List<BCEvent> events, {bool limited = false}) => BCRoom(
      '!r:l',
      latestEvent: events.isEmpty ? null : events.last,
      newEvents: events,
      limited: limited,
    );
    final store = RoomStore();
    int run() => store.merge(const []).single.latestRepeat;
    store.merge([
      tick([ev(r'$1')]),
    ]);
    expect(run(), 1);
    store.merge([
      tick([ev(r'$2')]),
    ]);
    store.consumeDeltas();
    store.merge([tick(const [])]);
    // The same event delivered again is not one more repeat.
    store.merge([
      tick([ev(r'$2')]),
    ]);
    expect(run(), 2);
    store.merge([
      tick([ev(r'$3', body: 'other'), ev(r'$4'), ev(r'$5')]),
    ]);
    expect(run(), 2);
    store.merge([
      tick([ev(r'$9')], limited: true),
    ]);
    expect(run(), 1);
  });
}
