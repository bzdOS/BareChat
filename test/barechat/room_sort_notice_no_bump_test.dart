// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:flutter_test/flutter_test.dart';

const _me = '@me:x';

BCEvent _ev(
  String id,
  int ts, {
  String sender = '@bot:x',
  String type = 'm.room.message',
  String? msgtype = 'm.text',
  Map<String, dynamic>? content,
}) => BCEvent(
  id,
  senderId: sender,
  eventType: type,
  messageType: msgtype,
  originServerTs: ts,
  body: 'b',
  content: content,
);

BCRoom _room(String id, BCEvent? ev) => BCRoom(
  id,
  membership: BCMembership.join,
  latestEvent: ev,
  latestEventTime: ev?.originServerTs ?? 0,
);

List<String> _ids(RoomStore s) => s.rooms.map((r) => r.id).toList();
int _act(RoomStore s, String id) => s.byId(id)!.activityTime;

void main() {
  group('chat-list order ignores non-bumping events', () {
    late RoomStore store;
    setUp(() {
      store = RoomStore(ownUserId: () => _me);
      store.merge([
        _room('!a', _ev('\$a1', 100, sender: '@u:x')),
        _room('!b', _ev('\$b1', 200, sender: '@u:x')),
      ]);
    });

    test('notice from another user does not lift its room', () {
      // Prod (room_store.dart:75-78): "No order is decided here: the chat
      // list's order is the core's" — RoomStore.rooms is not sorted. The
      // invariant this test guards is activityTime (the bump signal).
      expect(_act(store, '!b'), 200);
      expect(_act(store, '!a'), 100);
      store.merge([_room('!a', _ev('\$a2', 300, msgtype: 'm.notice'))]);
      expect(_act(store, '!a'), 100);
      // the preview still shows the notice
      expect(store.byId('!a')!.latestEvent!.id, '\$a2');
      // a second notice burst still does not move it
      store.merge([_room('!a', _ev('\$a3', 400, msgtype: 'm.notice'))]);
      expect(_act(store, '!a'), 100);
    });

    test('text from another user lifts its room', () {
      store.merge([_room('!a', _ev('\$a2', 300, msgtype: 'm.notice'))]);
      store.merge([_room('!a', _ev('\$a3', 350))]);
      expect(_act(store, '!a'), 350);
      expect(_act(store, '!a'), greaterThan(_act(store, '!b')));
    });

    test('own notice lifts its room', () {
      store.merge([
        _room('!a', _ev('\$a2', 300, sender: _me, msgtype: 'm.notice')),
      ]);
      expect(_act(store, '!a'), 300);
      expect(_act(store, '!a'), greaterThan(_act(store, '!b')));
    });

    test('edit, reaction, redaction and state event do not lift', () {
      store.merge([
        _room(
          '!a',
          _ev(
            '\$e',
            300,
            content: {
              'm.relates_to': {'rel_type': 'm.replace', 'event_id': '\$a1'},
            },
          ),
        ),
      ]);
      expect(_act(store, '!a'), 100);
      store.merge([
        _room('!a', _ev('\$r', 310, type: 'm.reaction', msgtype: null)),
      ]);
      expect(_act(store, '!a'), 100);
      store.merge([
        _room('!a', _ev('\$d', 320, type: 'm.room.redaction', msgtype: null)),
      ]);
      expect(_act(store, '!a'), 100);
      store.merge([
        _room('!a', _ev('\$s', 330, type: 'm.room.topic', msgtype: null)),
      ]);
      expect(_act(store, '!a'), 100);
    });

    test('encrypted event (undecryptable) lifts its room', () {
      store.merge([
        _room('!a', _ev('\$u', 300, type: 'm.room.encrypted', msgtype: null)),
      ]);
      expect(_act(store, '!a'), 300);
      expect(_act(store, '!a'), greaterThan(_act(store, '!b')));
    });

    test('notice-only rooms keep first-seen order, not each new notice', () {
      store.merge([
        _room('!n1', _ev('\$n1', 500, msgtype: 'm.notice')),
        _room('!n2', _ev('\$n2', 600, msgtype: 'm.notice')),
      ]);
      // Prod: RoomStore.rooms has no order (room_store.dart:75-78). The
      // invariant is that notice-only rooms keep their initial activity
      // time and do not climb on later notices.
      expect(_act(store, '!n1'), 500);
      expect(_act(store, '!n2'), 600);
      store.merge([_room('!n1', _ev('\$n3', 700, msgtype: 'm.notice'))]);
      expect(_act(store, '!n1'), 500);
      expect(_act(store, '!n2'), 600);
    });
  });
}
