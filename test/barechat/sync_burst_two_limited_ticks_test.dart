// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A burst of 20 messages arrives over two consecutive capped syncs. The first
// capped sync starts a backfill; the second one arrives while that backfill is
// still running. The second sync's prev_batch is the only pointer to the
// messages between the two tails, so dropping it loses them for good: the
// room shows 17 of 20 and nothing ever asks for the rest.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!burst:localhost';
const _total = 20;

BCEvent _event(int n) => BCEvent(
  'm$n',
  senderId: '@bob:localhost',
  body: 'm$n',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + n,
);

/// Token `pN` means "everything up to and including message N is older".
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
    if (from == null) return BCMessagesResult(const [], end: '');
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    final upTo = int.parse(from.substring(1));
    return BCMessagesResult([
      for (var n = upTo; n >= 1; n--) _event(n),
    ], end: '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _tick(String batch, List<int> ids, String prevBatch) {
  final room = BCRoom.fromJson({
    'id': _roomId,
    'new_events': [
      for (final n in ids)
        {
          'id': 'm$n',
          'sender_id': '@bob:localhost',
          'event_type': 'm.room.message',
          'content': {'body': 'm$n', 'msgtype': 'm.text'},
          'origin_server_ts': 1700000000000 + n,
        },
    ],
    'limited': true,
    'prev_batch': prevBatch,
  });
  return BCSyncResult(batch, rooms: [room]);
}

void main() {
  // The controller reads its reaction ids from preferences; without a mock
  // that read waits on a platform channel nobody answers.
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('a capped sync arriving during a backfill is still backfilled', (tester) async {
    final backend = _FakeBackend();
    BareChatBackend.injectTestBackend(backend);
    final ctrl = ChatController(_roomId, BareChatBackend());
    // The first load reads the failed-send store: real I/O, so it runs
    // outside the fake-time zone. Everything after it uses fake time.
    await tester.runAsync(ctrl.loadMessages);

    // Server caps each tick: messages 1-10 are withheld from the first tick
    // (tail 11-12), 1-18 from the second (tail 19-20).
    backend.pollResults = [
      _tick('b1', [11, 12], 'p10'),
      _tick('b2', [19, 20], 'p18'),
    ];
    await BareChatBackend().startSync();
    await tester.pump(const Duration(seconds: 20));
    // addTearDown runs after the pending-timer check: stop the poll and
    // dispose the controller (its self-destruct ticker) here.
    BareChatBackend().stopSync();
    ctrl.dispose();

    final ids = ctrl.events.map((e) => e.id).toSet();
    final missing = [
      for (var n = 1; n <= _total; n++)
        if (!ids.contains('m$n')) 'm$n',
    ];
    expect(
      missing,
      isEmpty,
      reason:
          'the second capped sync pointed at the messages between the two '
          'tails; backfills asked for ${backend.getMessagesFrom}',
    );
  });
}
