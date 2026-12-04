// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// START_UNREACT_CHIP_TEST
// purpose: A reaction this user took back stays gone when the room store
//   hands the open chat the room's previous sync delta again.
// intent: The store keeps the last tick's new events on the room and every
//   later emission (here: a tick for another room) replays them. The chip
//   removed at once by the un-react must not come back from that replay
//   before the server's redaction arrives. A failed redact must let the
//   server copy back in.
// END_UNREACT_CHIP_TEST
const _roomId = '!r:localhost';
const _msgId = r'$m';

Map<String, dynamic> _wire(String id, String type, Map<String, dynamic> c) => {
  'id': id,
  'sender_id': '@me:localhost',
  'body': '',
  'formatted_body': '',
  'message_type': '',
  'event_type': type,
  'origin_server_ts': 1700000005000,
  'redacted': false,
  'status': 'sent',
  'content': c,
};

// The room already carries a latest event, so the store has no preview to
// hydrate (which would reset the delta) and keeps the tick's new events.
BCRoom _room(String id, List<Map<String, dynamic>> evs) => BCRoom(
  id,
  name: id,
  membership: BCMembership.join,
  latestEventTime: 1700000004000,
  latestEvent: BCEvent(
    r'$m',
    senderId: '@a:localhost',
    body: 'hi',
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: 1700000004000,
    status: BCEventStatus.sent,
  ),
  newEvents: [for (final e in evs) BCEvent.fromJson(e)],
);

class _Backend implements MatrixBackend {
  final List<BCSyncResult> polls = [];
  bool failRedact = false;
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
    if (failRedact) throw Exception('rejected');
    redacted.add(eventId);
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    BCEvent.fromJson({
      ..._wire(_msgId, 'm.room.message', {'body': 'hi', 'msgtype': 'm.text'}),
      'body': 'hi',
      'message_type': 'm.text',
    }),
  ], end: '');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Future<void> _tick(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 1300));
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  Future<(_Backend, ChatController, BCEvent)> open(WidgetTester tester) async {
    final backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
    final ctrl = ChatController(_roomId, BareChatBackend());
    await tester.runAsync(ctrl.loadMessages);
    backend.polls.add(
      BCSyncResult('n1', rooms: [
        _room(_roomId, [
          _wire(r'$X', 'm.reaction', {
            'm.relates_to': {
              'rel_type': 'm.annotation',
              'event_id': _msgId,
              'key': '\u{1F44D}',
            },
          }),
        ]),
      ]),
    );
    await BareChatBackend().startSync();
    await _tick(tester);
    expect(ctrl.groupedReactions()[_msgId]?.length, 1);
    final chip = ctrl.groupedReactions()[_msgId]!.single;
    return (backend, ctrl, chip);
  }

  testWidgets('un-reacted chip does not return with a replayed sync delta', (
    tester,
  ) async {
    final (backend, ctrl, chip) = await open(tester);
    await tester.runAsync(() => ctrl.deleteMessage(chip, reason: kUnreactReason));
    expect(backend.redacted, [r'$X']);
    expect(ctrl.groupedReactions(), isEmpty);
    // a tick that lists no room: the store still emits every room, ours with
    // the delta of the earlier tick
    backend.polls.add(BCSyncResult('n2', rooms: const []));
    await _tick(tester);
    await _tick(tester);
    expect(backend.polls, isEmpty, reason: 'the empty tick was polled');
    expect(ctrl.groupedReactions(), isEmpty);
    BareChatBackend().stopSync();
    ctrl.dispose();
  });

  testWidgets('failed un-react lets the server copy back in', (tester) async {
    final (backend, ctrl, chip) = await open(tester);
    backend.failRedact = true;
    expect(
      await tester.runAsync(() => ctrl.deleteMessage(chip, reason: kUnreactReason)),
      isFalse,
    );
    expect(ctrl.groupedReactions()[_msgId]?.length, 1);
    BareChatBackend().stopSync();
    ctrl.dispose();
  });
}
