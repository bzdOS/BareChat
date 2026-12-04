// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A room joined while its sender is mid-burst: the first `/messages` page is
// the newest 30 of 40 messages (11..40), and a capped sync lands afterwards
// carrying an OLDER tail (6..10) plus the prev_batch before it. The newest
// messages must stay at the newest end of the timeline and every message must
// be present exactly once; before the fix the older tail was prepended as if
// it were the newest content, so the room opened showing msg 6-10 at the
// bottom with 11..40 unreachable above them.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

const _roomId = '!long:localhost';

String _id(int i) => '\$m$i';

BCEvent _event(int i) => BCEvent(
  _id(i),
  senderId: '@bob:localhost',
  body: 'msg $i long room',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + i * 1000,
);

class _FakeBackend implements MatrixBackend {
  final List<String?> getMessagesFrom = [];
  List<BCSyncResult?> pollResults = const [];
  int _pollIndex = 0;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_pollIndex >= pollResults.length) return null;
    return pollResults[_pollIndex++];
  }

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    getMessagesFrom.add(from);
    if (from == null) {
      // Newest page: 40 down to 11.
      return BCMessagesResult([
        for (var i = 40; i >= 11; i--) _event(i),
      ], end: 'tok-before-11');
    }
    if (from == 'prev-before-6') {
      return BCMessagesResult([
        for (var i = 5; i >= 1; i--) _event(i),
      ], end: '');
    }
    return BCMessagesResult([for (var i = 10; i >= 1; i--) _event(i)], end: '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _cappedTick() {
  final dynamic room = BCRoom.fromJson({
    'id': _roomId,
    'new_events': [
      for (var i = 6; i <= 10; i++)
        {
          'id': _id(i),
          'sender_id': '@bob:localhost',
          'event_type': 'm.room.message',
          'origin_server_ts': 1700000000000 + i * 1000,
          'content': {'body': 'msg $i long room', 'msgtype': 'm.text'},
        },
    ],
    'limited': true,
    'prev_batch': 'prev-before-6',
  });
  return BCSyncResult('batch1', rooms: [room as BCRoom]);
}

void main() {
  tearDown(BareChatBackend.resetBackend);

  testWidgets('an older capped tail does not displace the newest messages', (tester) async {
    final backend = _FakeBackend();
    BareChatBackend.injectTestBackend(backend);
    final ctrl = ChatController(_roomId, BareChatBackend());

    await tester.runAsync(ctrl.loadMessages);
    expect(ctrl.events.first.id, _id(40), reason: 'precondition');

    backend.pollResults = [_cappedTick()];
    await BareChatBackend().startSync();
    addTearDown(() => BareChatBackend().stopSync());
    await tester.pump(const Duration(milliseconds: 1300));

    expect(
      ctrl.events.first.id,
      _id(40),
      reason: 'the newest message must stay at the newest end of the list',
    );
    expect(
      ctrl.events.map((e) => e.id).toList(),
      [for (var i = 40; i >= 1; i--) _id(i)],
      reason: 'all 40 messages exactly once, strictly newest-first',
    );
    BareChatBackend().stopSync();
    ctrl.dispose();
  });

  testWidgets(
    'scrolling back after a capped sync does not duplicate messages',
    (tester) async {
      final backend = _FakeBackend();
      BareChatBackend.injectTestBackend(backend);
      final ctrl = ChatController(_roomId, BareChatBackend());

      await tester.runAsync(ctrl.loadMessages);
      backend.pollResults = [_cappedTick()];
      await BareChatBackend().startSync();
      addTearDown(() => BareChatBackend().stopSync());
      await tester.pump(const Duration(milliseconds: 1300));
      await tester.runAsync(ctrl.loadMore);

      final ids = ctrl.events.map((e) => e.id).toList();
      expect(ids.toSet().length, ids.length, reason: 'no duplicate events');
      expect(ids, hasLength(40));
      BareChatBackend().stopSync();
      ctrl.dispose();
    },
  );
}
