// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An open room that keeps receiving new newest events sends read receipts
// through a timer gate (first one at once, then at most one per gate
// interval, the newest trailing), and never loses the newest event's receipt
// when the room is left while one is still waiting.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!thr:localhost';

class _FakeBackend implements MatrixBackend {
  final List<String> receipts = [];
  int polls = 0;
  // Events carried by each sync poll (the newest one is the last).
  int perPoll = 1;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    final ev = [
      for (var i = 0; i < perPoll; i++)
        {
          'id': '\$e${polls}_$i',
          'sender_id': '@bob:localhost',
          'event_type': 'm.room.message',
          'content': {'body': 'hi', 'msgtype': 'm.text'},
          'origin_server_ts': 1700000000000 + polls * 1000 + i,
        },
    ];
    return BCSyncResult(
      'b$polls',
      rooms: [BCRoom.fromJson({'id': _roomId, 'new_events': ev})],
    );
  }

  @override
  Future<void> markRead(String roomId, String eventId) async =>
      receipts.add(eventId);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    BareChatBackend.resetBackend();
    ChatController.receiptMinInterval = const Duration(seconds: 1);
  });

  testWidgets('storm into an open room: few receipts, the last is the newest', (
    tester,
  ) async {
    ChatController.receiptMinInterval = const Duration(seconds: 2);
    final b = _FakeBackend()..perPoll = 30;
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    await BareChatBackend().startSync();
    // 10 polls with 30 events each, a new newest event every second.
    await tester.pump(const Duration(milliseconds: 10500));
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 3));
    // ignore: avoid_print
    print('COUNT polls=${b.polls} receipts=${b.receipts.length} '
        'last=${b.receipts.last}');
    expect(b.receipts.length, lessThanOrEqualTo(6));
    expect(b.receipts.last, '\$e${b.polls}_29');
    c.dispose();
  });

  testWidgets('a single new event is marked read at once', (tester) async {
    final b = _FakeBackend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    await BareChatBackend().startSync();
    await tester.pump(const Duration(milliseconds: 1100));
    BareChatBackend().stopSync();
    expect(b.receipts, ['\$e1_0']);
    c.dispose();
  });

  testWidgets('leaving the room while a receipt waits still marks the newest', (
    tester,
  ) async {
    ChatController.receiptMinInterval = const Duration(seconds: 5);
    final b = _FakeBackend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    await BareChatBackend().startSync();
    // Poll 1 sends at once; poll 2 (1 s later) waits behind the gate.
    await tester.pump(const Duration(milliseconds: 2100));
    expect(b.receipts, ['\$e1_0']);
    c.dispose();
    BareChatBackend().stopSync();
    await tester.pump();
    expect(b.receipts, ['\$e1_0', '\$e2_0']);
  });
}
