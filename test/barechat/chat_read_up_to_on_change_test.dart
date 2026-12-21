// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-034: an open chat asks the core for the read-up-to marker only when
// something in THIS room changed, not on every ~1 Hz sync tick (the tick
// carries every room, so "the room is present" is no signal).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!read:localhost';
const _otherId = '!other:localhost';

class _FakeBackend implements MatrixBackend {
  BCSyncResult? next;
  int readUpToCalls = 0;
  String readUpToId = r'$a';

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    final r = next;
    next = null;
    return r;
  }

  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async {
    readUpToCalls++;
    return {'read_up_to_event_id': readUpToId};
  }

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];

  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _tick({
  int unread = 0,
  String? newEventId,
  int otherUnread = 0,
}) {
  final dynamic room = BCRoom.fromJson({
    'id': _roomId,
    'merged_unread_count': unread,
    'merged_notification_count': unread,
    'merged_has_new_messages': unread > 0,
    if (newEventId != null)
      'new_events': [
        {
          'id': newEventId,
          'sender_id': '@bob:localhost',
          'event_type': 'm.room.message',
          'origin_server_ts': 1700000000000,
          'content': {'body': 'hi', 'msgtype': 'm.text'},
        },
      ],
  });
  final dynamic other = BCRoom.fromJson({
    'id': _otherId,
    'merged_unread_count': otherUnread,
    'merged_notification_count': otherUnread,
    'merged_has_new_messages': otherUnread > 0,
  });
  return BCSyncResult('b', rooms: [room as BCRoom, other as BCRoom]);
}

void main() {
  late _FakeBackend backend;
  late ChatController ctrl;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = _FakeBackend();
    BareChatBackend.injectTestBackend(backend);
    ctrl = ChatController(_roomId, BareChatBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  Future<void> tick(WidgetTester t, BCSyncResult r) async {
    backend.next = r;
    // SyncUseCase drains one poll on start, then falls back to a 2s safety
    // timer when no wake source is present (prod: Rust wake; this fake has none).
    await t.pump(const Duration(milliseconds: 2100));
    // The ask's continuation runs on the real event loop, not fake time.
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }

  Future<void> finish(WidgetTester t) async {
    BareChatBackend().stopSync();
    ctrl.dispose();
    await t.pump();
  }

  // covers: REQ-MISC-034
  testWidgets('five unchanged ticks ask for the marker once, not five times',
      (t) async {
    await BareChatBackend().startSync();
    await tick(t, _tick());
    expect(backend.readUpToCalls, 1, reason: 'first tick loads it');
    for (var i = 0; i < 5; i++) {
      await tick(t, _tick());
    }
    expect(backend.readUpToCalls, 1);
    await finish(t);
  });

  // covers: REQ-MISC-034
  testWidgets('a new event in this room asks once more', (t) async {
    await BareChatBackend().startSync();
    await tick(t, _tick());
    await tick(t, _tick());
    expect(backend.readUpToCalls, 1);
    await tick(t, _tick(newEventId: r'$n1'));
    expect(backend.readUpToCalls, 2);
    await finish(t);
  });

  // covers: REQ-MISC-034
  testWidgets('only this room unread count changing asks and updates marker',
      (t) async {
    await BareChatBackend().startSync();
    await tick(t, _tick());
    expect(ctrl.readUpToEventId, r'$a');
    backend.readUpToId = r'$b';
    await tick(t, _tick(unread: 2));
    expect(backend.readUpToCalls, 2);
    expect(ctrl.readUpToEventId, r'$b');
    await finish(t);
  });

  // covers: REQ-MISC-034
  testWidgets('only another room changing asks nothing', (t) async {
    await BareChatBackend().startSync();
    await tick(t, _tick());
    expect(backend.readUpToCalls, 1);
    await tick(t, _tick(otherUnread: 4));
    await tick(t, _tick(otherUnread: 5));
    expect(backend.readUpToCalls, 1);
    await finish(t);
  });
}
