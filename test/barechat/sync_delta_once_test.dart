// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// START_SYNC_DELTA_ONCE_TEST
// purpose: A tick's timeline delta reaches the open chat once.
// intent: The store used to keep the delta on the room, so every later
//   emission (an empty tick, another room's tick) delivered it again and the
//   chat re-added what the user had just removed. Here a message is delivered,
//   deleted locally, and two further ticks must not bring its text back; a
//   genuinely new tick must still be applied; the room's counters survive the
//   delta being consumed.
// END_SYNC_DELTA_ONCE_TEST
const _roomId = '!r:localhost';
const _otherId = '!o:localhost';

BCEvent _msg(String id, String body, {String sender = '@me:localhost'}) =>
    BCEvent(
      id,
      senderId: sender,
      body: body,
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: 1700000005000,
      status: BCEventStatus.sent,
    );

BCRoom _room(String id, List<BCEvent> evs, {int unread = 0}) => BCRoom(
  id,
  name: id,
  membership: BCMembership.join,
  latestEventTime: 1700000004000,
  latestEvent: _msg(r'$old', 'old', sender: '@a:localhost'),
  notificationCount: unread,
  unreadCount: unread,
  newEvents: evs,
);

class _Backend implements MatrixBackend {
  final List<BCSyncResult> polls = [];
  final redacted = <String>[];
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async =>
      polls.isEmpty ? null : polls.removeAt(0);
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    redacted.add(eventId);
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async =>
      BCMessagesResult([_msg(r'$old', 'old', sender: '@a:localhost')], end: '');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Future<void> _tick(WidgetTester tester) async {
  // The fallback poll of a backend without a wake source is one per 2 s.
  await tester.pump(const Duration(milliseconds: 2100));
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  Future<(_Backend, ChatController)> open(WidgetTester tester) async {
    final backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
    final ctrl = ChatController(_roomId, BareChatBackend());
    await tester.runAsync(ctrl.loadMessages);
    backend.polls.add(
      BCSyncResult(
        'n1',
        rooms: [
          _room(_roomId, [_msg(r'$mine', 'hello')]),
        ],
      ),
    );
    await BareChatBackend().startSync();
    await _tick(tester);
    expect(
      ctrl.events.any((e) => e.id == r'$mine' && e.body == 'hello'),
      isTrue,
    );
    return (backend, ctrl);
  }

  testWidgets('locally deleted own message stays deleted over later ticks', (
    tester,
  ) async {
    final (backend, ctrl) = await open(tester);
    final mine = ctrl.events.firstWhere((e) => e.id == r'$mine');
    await tester.runAsync(() => ctrl.deleteMessage(mine));
    expect(backend.redacted, [r'$mine']);
    expect(ctrl.events.any((e) => e.body == 'hello' && !e.redacted), isFalse);
    backend.polls.add(BCSyncResult('n2', rooms: const []));
    await _tick(tester);
    backend.polls.add(
      BCSyncResult(
        'n3',
        rooms: [
          _room(_otherId, [_msg(r'$x', 'elsewhere')]),
        ],
      ),
    );
    await _tick(tester);
    await _tick(tester);
    expect(backend.polls, isEmpty);
    expect(ctrl.events.any((e) => e.body == 'hello' && !e.redacted), isFalse);
    BareChatBackend().stopSync();
    ctrl.dispose();
  });

  testWidgets('a later emission carries no delta of the earlier tick', (
    tester,
  ) async {
    final backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
    final seen = <List<String>>[];
    final sub = BareChatBackend().onSync.listen((r) {
      seen.add([
        for (final room in r.rooms.where((x) => x.id == _roomId))
          ...room.newEvents.map((e) => e.id),
      ]);
    });
    backend.polls.add(
      BCSyncResult(
        'n1',
        rooms: [
          _room(_roomId, [_msg(r'$a', 'a')], unread: 2),
        ],
      ),
    );
    await BareChatBackend().startSync();
    await _tick(tester);
    backend.polls.add(BCSyncResult('n2', rooms: const []));
    await _tick(tester);
    backend.polls.add(
      BCSyncResult(
        'n3',
        rooms: [
          _room(_otherId, [_msg(r'$x', 'x')]),
        ],
      ),
    );
    await _tick(tester);
    await _tick(tester);
    expect(backend.polls, isEmpty);
    expect(seen.first, [r'$a'], reason: 'the tick itself delivers the delta');
    expect(seen.length, greaterThanOrEqualTo(3));
    for (final later in seen.skip(1)) {
      expect(later, isEmpty, reason: 'a delta is delivered once');
    }
    expect(
      BareChatBackend().rooms.firstWhere((r) => r.id == _roomId).unreadCount,
      2,
    );
    unawaited(sub.cancel());
    BareChatBackend().stopSync();
  });

  testWidgets('a real new tick is still applied after earlier ones', (
    tester,
  ) async {
    final (backend, ctrl) = await open(tester);
    backend.polls.add(BCSyncResult('n2', rooms: const []));
    await _tick(tester);
    backend.polls.add(
      BCSyncResult(
        'n3',
        rooms: [
          _room(_roomId, [_msg(r'$new', 'fresh', sender: '@a:localhost')]),
        ],
      ),
    );
    await _tick(tester);
    expect(ctrl.events.any((e) => e.id == r'$new'), isTrue);
    BareChatBackend().stopSync();
    ctrl.dispose();
  });

  group('RoomStore.consumeDeltas', () {
    test('clears the delta but keeps counters, preview and membership', () {
      final store = RoomStore();
      store.merge([
        _room(_roomId, [_msg(r'$a', 'a')], unread: 3),
      ]);
      expect(store.byId(_roomId)!.newEvents, hasLength(1));
      store.consumeDeltas();
      final r = store.byId(_roomId)!;
      expect(r.newEvents, isEmpty);
      expect(r.notificationCount, 3);
      expect(r.unreadCount, 3);
      expect(r.latestEvent?.id, r'$old');
      expect(r.membership, BCMembership.join);
    });

    test('a room merged after consuming carries its own new delta', () {
      final store = RoomStore();
      store.merge([
        _room(_roomId, [_msg(r'$a', 'a')], unread: 1),
      ]);
      store.consumeDeltas();
      store.merge([
        _room(_roomId, [_msg(r'$b', 'b')], unread: 2),
      ]);
      expect(store.byId(_roomId)!.newEvents.map((e) => e.id), [r'$b']);
      expect(store.byId(_roomId)!.notificationCount, 2);
    });

    test('an emitted room object keeps its delta', () {
      final store = RoomStore();
      final emitted = store.merge([
        _room(_roomId, [_msg(r'$a', 'a')]),
      ]);
      store.consumeDeltas();
      expect(emitted.single.newEvents, hasLength(1));
    });
  });
}
