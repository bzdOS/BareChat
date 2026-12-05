// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An open chat tells the server "read up to here" once for each newest event.
// A sync that carries only receipts, or that changes the newest event in place
// (a decrypted copy replacing the undecrypted one), must not send another
// receipt for the same event; a new message sends one for itself; an event that
// only exists locally (`~...`) is never sent.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!rcpt:localhost';

class _FakeBackend implements MatrixBackend {
  final List<String> receipts = [];
  List<BCSyncResult?> _results = const [];
  int _pollIndex = 0;
  set pollResults(List<BCSyncResult?> r) {
    _results = r;
    _pollIndex = 0;
  }

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_pollIndex >= _results.length) return null;
    return _results[_pollIndex++];
  }

  @override
  Future<void> markRead(String roomId, String eventId) async {
    receipts.add('$roomId $eventId');
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    // The newest event is still undecrypted when the room is opened.
    return BCMessagesResult([
      BCEvent(
        r'$e1',
        senderId: '@bob:localhost',
        eventType: 'm.room.encrypted',
        originServerTs: 1700000000000,
      ),
    ], end: '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _json(String id, {String type = 'm.room.message'}) => {
  'id': id,
  'sender_id': '@bob:localhost',
  'event_type': type,
  'content': {'body': 'hi $id', 'msgtype': 'm.text'},
  'origin_server_ts': 1700000000000,
};

BCSyncResult _tick(String batch, [List<Map<String, dynamic>> events = const []]) =>
    BCSyncResult(
      batch,
      rooms: [BCRoom.fromJson({'id': _roomId, 'new_events': events})],
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('one receipt per newest event; receipt-only and in-place ticks send none', (
    tester,
  ) async {
    final backend = _FakeBackend();
    BareChatBackend.injectTestBackend(backend);
    final ctrl = ChatController(_roomId, BareChatBackend());
    await tester.runAsync(ctrl.loadMessages);
    expect(backend.receipts, ['$_roomId \$e1'], reason: 'opening the room');

    // Three receipt-only ticks (a room entry with no timeline events), then
    // the decrypted copy of the same newest event, then a new message.
    backend.pollResults = [
      _tick('b1'),
      _tick('b2'),
      _tick('b3'),
      _tick('b4', [_json(r'$e1')]),
    ];
    await BareChatBackend().startSync();
    await tester.pump(const Duration(seconds: 10));
    expect(
      backend.receipts,
      ['$_roomId \$e1'],
      reason: 'receipt-only and in-place ticks must not send a receipt again',
    );
    expect(ctrl.events.first.eventType, 'm.room.message', reason: 'copy replaced');

    backend.pollResults = [_tick('b5', [_json(r'$e2')])];
    await tester.pump(const Duration(seconds: 10));
    BareChatBackend().stopSync();
    ctrl.dispose();
    expect(backend.receipts, ['$_roomId \$e1', '$_roomId \$e2']);
  });
}
