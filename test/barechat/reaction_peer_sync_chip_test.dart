// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// START_REACTION_PEER_SYNC_CHIP_TEST
// purpose: A reaction put by the other side, arriving as the Rust sync loop
//   serialises it (room JSON with new_events), must become a chip in an open
//   ChatController after the same BCRoom.fromJson -> RoomStore.merge ->
//   onSync hops the app makes.
// intent: Offline, no stand: the wire JSON is built by hand in the shape
//   native raw_timeline_to_json produces.
// END_REACTION_PEER_SYNC_CHIP_TEST
const _roomId = '!r:localhost';
const _msgId = r'$m';

Map<String, dynamic> _wire(
  String id,
  String type,
  Map<String, dynamic> c, {
  String body = '',
  int ts = 1700000000000,
}) => {
  'id': id,
  'sender_id': '@a:localhost',
  'body': body,
  'formatted_body': '',
  'message_type': (c['msgtype'] ?? '').toString(),
  'event_type': type,
  'origin_server_ts': ts,
  'redacted': false,
  'status': 'sent',
  'content': c,
};

Map<String, dynamic> _roomJson(List<Map<String, dynamic>> evs) => {
  'id': _roomId,
  'name': 'r',
  'membership': 'join',
  'new_events': evs,
};

class _Backend implements MatrixBackend {
  List<BCSyncResult?> pollResults = const [];
  int _i = 0;
  @override
  String? get userId => '@b:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async =>
      _i >= pollResults.length ? null : pollResults[_i++];
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    BCEvent.fromJson(
      _wire(_msgId, 'm.room.message', {
        'body': 'hi',
        'msgtype': 'm.text',
      }, body: 'hi'),
    ),
  ], end: '');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('peer reaction delivered by a sync tick is a chip', (tester) async {
    final backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
    final ctrl = ChatController(_roomId, BareChatBackend());
    await tester.runAsync(ctrl.loadMessages);
    expect(ctrl.events.map((e) => e.id).toList(), [_msgId]);

    backend.pollResults = [
      BCSyncResult('n1', rooms: [
        BCRoom.fromJson(
          _roomJson([
            _wire(r'$X', 'm.reaction', {
              'm.relates_to': {
                'rel_type': 'm.annotation',
                'event_id': _msgId,
                'key': '\u{1F44D}',
              },
            }, ts: 1700000005000),
          ]),
        ),
      ]),
    ];
    await BareChatBackend().startSync();
    addTearDown(() => BareChatBackend().stopSync());
    await tester.pump(const Duration(milliseconds: 1300));
    // ignore: avoid_print
    print(
      'events=${ctrl.events.map((e) => '${e.id}:${e.eventType}').toList()} '
      'chips=${ctrl.groupedReactions().keys.toList()}',
    );
    expect(ctrl.groupedReactions()[_msgId]?.length, 1);
    BareChatBackend().stopSync();
    ctrl.dispose();
  });
}
