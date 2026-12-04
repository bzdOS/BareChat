// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A capped sync whose gap is larger than one page (30) must be back-filled by
// paging backwards until the page reaches an event that is already known, and
// must stop there instead of fetching the whole history.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!pages:localhost';

BCEvent _event(int n) => BCEvent(
  'm$n',
  senderId: '@bob:localhost',
  body: 'm$n',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + n,
);

/// Token `pN` means "messages N and older". Pages hold up to 30 events.
class _FakeBackend implements MatrixBackend {
  final List<String?> getMessagesFrom = [];
  List<BCSyncResult?> pollResults = const [];
  int _pollIndex = 0;
  List<BCEvent> initial = const [];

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
    if (from == null) return BCMessagesResult(initial, end: '');
    final upTo = int.parse(from.substring(1));
    final lowest = upTo - 29 < 1 ? 1 : upTo - 29;
    return BCMessagesResult([
      for (var n = upTo; n >= lowest; n--) _event(n),
    ], end: lowest > 1 ? 'p${lowest - 1}' : '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _tick(List<int> ids, String prevBatch) {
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
  return BCSyncResult('b1', rooms: [room]);
}

Future<ChatController> _run(WidgetTester tester, _FakeBackend backend) async {
  BareChatBackend.injectTestBackend(backend);
  final ctrl = ChatController(_roomId, BareChatBackend());
  // The first load reads the failed-send store: real I/O, so it runs outside
  // the fake-time zone. Everything after it uses fake time.
  await tester.runAsync(ctrl.loadMessages);
  await BareChatBackend().startSync();
  await tester.pump(const Duration(seconds: 3));
  // addTearDown runs after the pending-timer check: stop the poll and
  // dispose the controller (its self-destruct ticker) here.
  BareChatBackend().stopSync();
  ctrl.dispose();
  return ctrl;
}

void main() {
  // The controller reads its reaction ids from preferences; without a mock
  // that read waits on a platform channel nobody answers.
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('a 75-message gap is fully back-filled across several pages', (tester) async {
    final backend = _FakeBackend()
      ..pollResults = [
        _tick([76, 77, 78, 79, 80], 'p75'),
      ];
    final ctrl = await _run(tester, backend);
    final ids = ctrl.events.map((e) => e.id).toSet();
    final missing = [
      for (var n = 1; n <= 80; n++)
        if (!ids.contains('m$n')) 'm$n',
    ];
    expect(
      missing,
      isEmpty,
      reason: 'fetched from ${backend.getMessagesFrom}',
    );
  });

  testWidgets('paging stops at the first page that reaches a known event', (tester) async {
    final backend = _FakeBackend()
      ..initial = [for (var n = 40; n >= 31; n--) _event(n)]
      ..pollResults = [
        _tick([71, 72, 73, 74, 75], 'p70'),
      ];
    final ctrl = await _run(tester, backend);
    final ids = ctrl.events.map((e) => e.id).toSet();
    // p70 -> 70..41, p40 -> 40..11 reaches known m40 and stops.
    expect(backend.getMessagesFrom, [null, 'p70', 'p40']);
    expect(ids.contains('m41'), isTrue);
    expect(ids.contains('m1'), isFalse);
  });
}
