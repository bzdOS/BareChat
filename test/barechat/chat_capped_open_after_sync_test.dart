// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What a room does when the sync that said "I capped you" has already been
// consumed by the time the room is opened.
//
// sync_limited_backfill_controller_test.dart pins the path where the room IS
// open when the capping tick arrives: the controller pages the withheld history
// in from prev_batch. That is not the only order of events. A capping sync
// usually lands on the chat LIST, and the user opens the room afterwards — the
// room's own `/messages` call then returns the capped page with no sign that
// anything was withheld, because `/messages` does not repeat the sync's
// `limited` flag.
//
// This file pins what happens in that order, so the answer is a measurement
// rather than an assumption: whether the older page is ever asked for, and by
// which route.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

const _roomId = '!capped:localhost';

/// The whole history: eight messages, `$t1` oldest.
final _wholeHistory = <String>[for (var i = 1; i <= 8; i++) '\$t$i'];

BCEvent _event(String id) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: id,
  messageType: 'm.text',
  eventType: 'm.room.message',
);

/// A backend whose `/messages` caps like the homeserver in the device repro:
/// the first page is the newest tail of [tailSize] messages, and the token it
/// hands back is what pages the rest — or an empty string, which is what a
/// page with nothing more to give looks like.
class _FakeBackend implements MatrixBackend {
  final List<String?> getMessagesFrom = [];
  List<BCSyncResult?> pollResults = const [];
  int tailSize = 2;
  String endToken = r'$t6';
  int _pollIndex = 0;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_pollIndex >= pollResults.length) return null;
    return pollResults[_pollIndex++];
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    getMessagesFrom.add(from);
    if (from == null) {
      final tail = _wholeHistory.sublist(_wholeHistory.length - tailSize);
      return BCMessagesResult(tail.map(_event).toList(), end: endToken);
    }
    final older = _wholeHistory
        .where(
          (id) => int.parse(id.substring(2)) <= int.parse(from.substring(2)),
        )
        .toList();
    return BCMessagesResult(older.reversed.map(_event).toList(), end: '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() {
    BareChatBackend.injectTestBackend(_FakeBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  testWidgets('a room opened after the capping sync still pages the rest in', (tester) async {
    // 4 of 8, the device's repro: the tail the server was willing to hand over.
    final backend = _FakeBackend()
      ..tailSize = 4
      ..endToken = r'$t4';
    BareChatBackend.injectTestBackend(backend);

    // Order matters, and this is the order the device produced: the capping
    // sync lands while the chat LIST is showing — this room's entry carries
    // `limited` and `prev_batch` and nobody acting on it yet — and only then
    // is the room opened. The controller does not exist during that tick, so
    // it cannot act on the signal; whatever it does about the missing history
    // has to come from the room's own `/messages` answer.
    backend.pollResults = [
      BCSyncResult(
        'batch1',
        rooms: [
          BCRoom.fromJson({
            'id': _roomId,
            'new_events': const [],
            'limited': true,
            'prev_batch': r'$t4',
          }),
        ],
      ),
    ];
    await BareChatBackend().startSync();
    addTearDown(() => BareChatBackend().stopSync());
    await tester.pump(const Duration(milliseconds: 1300));

    final ctrl = ChatController(_roomId, BareChatBackend());

    await tester.runAsync(ctrl.loadMessages);
    expect(
      ctrl.events,
      hasLength(4),
      reason: 'precondition: the capped page is the tail of four.',
    );

    // What the user does next: scroll towards the older end, which is what
    // chat_view's own scroll handler turns into loadMore().
    await tester.runAsync(ctrl.loadMore);
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      ctrl.events,
      hasLength(_wholeHistory.length),
      reason:
          'the four messages the server withheld have to be reachable '
          'without waiting for another sync tick — otherwise the room shows a '
          'tail for as long as the room stays quiet, which is what the device '
          'repro shows (three swipes up, no older message built)',
    );
    BareChatBackend().stopSync();
    ctrl.dispose();
  });

  testWidgets(
    'a capped page with no token leaves the withheld history unreachable',
    (tester) async {
      // The other shape a capped page can take: the tail arrives and the token
      // to page the rest does not. Nothing in the room can then ask for the
      // withheld messages, so this records what the client does with it.
      final backend = _FakeBackend()
        ..tailSize = 4
        ..endToken = '';
      BareChatBackend.injectTestBackend(backend);

      final ctrl = ChatController(_roomId, BareChatBackend());

      await tester.runAsync(ctrl.loadMessages);
      await tester.runAsync(ctrl.loadMore);
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        ctrl.events,
        hasLength(4),
        reason:
            'measured: with no token from the capped page there is no '
            'route to the withheld history — scroll-up does nothing because '
            'hasMore is false. Whether that needs fixing is the head’s call; '
            'the test exists so the number is on record instead of a guess.',
      );
      expect(ctrl.hasMore, isFalse);
      ctrl.dispose();
    },
  );
}
