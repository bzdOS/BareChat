// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Controller half of the truncated-sync regression, companion to
// sync_limited_backfill_test.dart (which pins that the MODEL carries the
// signal: `limited` + `prev_batch` survive the trip through BCRoom).
//
// A homeserver that caps the timeline it hands out says so and says where the
// rest lives: the room arrives with `limited: true` and `prev_batch`, and the
// client is expected to page backwards from that token. This file pins the
// half that actually pages — a room whose history is eight messages, of which
// the first open/sync delivers only the newest two, must end up showing all
// eight. Without the backfill the room renders the two-message tail as if it
// were the whole history, and nothing ever asks for the rest: a silent,
// permanent loss with no error anywhere to notice it by.
//
// Driven through the live `onSync` stream (not through loadMessages()), so
// this cannot pass for the wrong reason of "reopening the room fixed it".
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!capped:localhost';

/// The whole history the server holds for this room: eight messages.
final _wholeHistory = <String>[
  for (var i = 1; i <= 8; i++)
    r'$t'
        '$i',
];

BCEvent _event(String id) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: id,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + int.parse(id.substring(2)),
);

/// A backend whose `/messages` behaves the way a capping server's does:
/// the first page (no token) is the tail it is willing to hand over, and
/// paging from that tail's `end` yields everything older.
class _FakeBackend implements MatrixBackend {
  /// `from` values passed to getMessages, in call order — the assertion on
  /// WHICH token the backfill paged from is the whole point.
  final List<String?> getMessagesFrom = [];

  /// Scripted syncPoll() results, consumed one per call.
  List<BCSyncResult?> pollResults = const [];

  int _pollIndex = 0;

  /// The two-message tail a capping server hands over first.
  List<String> get tail => _wholeHistory.sublist(6);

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
      // Opening the room: the capped page, and the token that points at
      // everything it left out.
      return BCMessagesResult(tail.map(_event).toList(), end: r'$t6');
    }
    // Paging backwards from the tail's token: everything older, and nothing
    // before that.
    final older = _wholeHistory
        .sublist(0, 6)
        .where(
          (id) => int.parse(id.substring(2)) <= int.parse(from.substring(2)),
        )
        .toList();
    return BCMessagesResult(older.reversed.map(_event).toList(), end: '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A sync tick for this room: [limited] says the tail it carries is a tail.
///
/// Built through `BCRoom.fromJson` and held as `dynamic` on purpose, the same
/// way sync_limited_backfill_test.dart is: this file has to compile against a
/// tree where the model carries the truncation signal AND against one where it
/// does not, so that "red" here means "the client never pages the withheld
/// history", not "the suite does not build".
BCSyncResult _tick({required bool limited}) {
  final dynamic room = BCRoom.fromJson({
    'id': _roomId,
    'new_events': [
      for (final id in _wholeHistory.sublist(6))
        {
          'id': id,
          'sender_id': '@bob:localhost',
          'event_type': 'm.room.message',
          'content': {'body': id, 'msgtype': 'm.text'},
        },
    ],
    if (limited) 'limited': true,
    if (limited) 'prev_batch': r'$t6',
  });
  return BCSyncResult('batch1', rooms: [room as BCRoom]);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(_FakeBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  test(
    'a room the server capped shows its tail first, not the whole history',
    () async {
      final ctrl = ChatController(_roomId, BareChatBackend());
      addTearDown(ctrl.dispose);

      await ctrl.loadMessages();

      expect(
        ctrl.events,
        hasLength(2),
        reason:
            'precondition: the capped page is only the newest two of the '
            'eight messages this room actually holds.',
      );
    },
  );

  testWidgets(
    'a sync that says it is truncated makes the client page the rest in',
    (tester) async {
      final backend = _FakeBackend();
      BareChatBackend.injectTestBackend(backend);

      final ctrl = ChatController(_roomId, BareChatBackend());

      await tester.runAsync(ctrl.loadMessages);
      expect(ctrl.events, hasLength(2), reason: 'precondition: tail only.');

      backend.pollResults = [_tick(limited: true)];
      await BareChatBackend().startSync();
      await tester.pump(const Duration(milliseconds: 1300));
      // addTearDown runs after the pending-timer check: stop the poll and
      // dispose the controller here.
      BareChatBackend().stopSync();
      ctrl.dispose();

      expect(
        backend.getMessagesFrom,
        contains(r'$t6'),
        reason:
            'the backfill must page from the prev_batch the sync carried — '
            'that token is the only pointer to the six withheld messages.',
      );
      expect(
        ctrl.events,
        hasLength(_wholeHistory.length),
        reason:
            'the room shows 2 of 8 after the capped sync and all 8 once the '
            'client has paged what the server withheld.',
      );
      for (final id in _wholeHistory) {
        expect(
          ctrl.events.map((e) => e.id),
          contains(id),
          reason:
              'every message of the room must be present, not just the tail.',
        );
      }
    },
  );

  testWidgets('a sync that claims no truncation does not re-page the room', (tester) async {
    final backend = _FakeBackend();
    BareChatBackend.injectTestBackend(backend);

    final ctrl = ChatController(_roomId, BareChatBackend());

    await tester.runAsync(ctrl.loadMessages);
    final callsAfterOpen = backend.getMessagesFrom.length;

    backend.pollResults = [_tick(limited: false)];
    await BareChatBackend().startSync();
    await tester.pump(const Duration(milliseconds: 1300));
    // addTearDown runs after the pending-timer check: stop the poll and
    // dispose the controller here.
    BareChatBackend().stopSync();
    ctrl.dispose();

    expect(
      backend.getMessagesFrom,
      hasLength(callsAfterOpen),
      reason:
          'the ordinary tick repeats roughly every 35s; without a '
          'truncation signal to act on it must not spend a fetch re-reading '
          'history the client already holds.',
    );
  });
}
