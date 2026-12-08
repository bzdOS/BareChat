// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// A group room with history that this (fresh) device cannot decrypt must never
// read «no messages yet» in the chat list: its row says an encrypted message
// is there (with the time of the last event), or shows the member count.
// The first sync of a new device asks for one timeline event per room; the
// room model is built from the core's room JSON exactly as the sync does,
// and a quiet account's empty preview fetch is retried by its own timer.

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _QuietBackend implements MatrixBackend {
  _QuietBackend(this.first, this.timelines);
  final BCSyncResult first;
  final List<List<BCEvent>> timelines;
  bool _served = false;
  int messageCalls = 0;

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_served) return null; // a quiet account: nothing new after the first
    _served = true;
    return first;
  }

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    final i = messageCalls < timelines.length
        ? messageCalls
        : timelines.length - 1;
    messageCalls++;
    return BCMessagesResult(List<BCEvent>.of(timelines[i]), end: '', start: '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _roomJson({
  Object? latestEvent,
  int latestTime = 0,
  int members = 0,
}) => {
  'id': '!g:localhost',
  'name': 'scn-033756',
  'membership': 'join',
  'is_encrypted': true,
  'is_direct_chat': false,
  'latest_event': latestEvent,
  'latest_event_time': latestTime,
  'member_count': members,
  'limited': true,
  'prev_batch': 't1',
  'new_events': latestEvent == null ? const [] : [latestEvent],
};

Map<String, dynamic> _utd(int ts) => {
  'id': r'$e1',
  'sender_id': '@peer:localhost',
  'body': '',
  'message_type': '',
  'event_type': 'm.room.encrypted',
  'origin_server_ts': ts,
  'utd_reason': 'unavailable',
  'content': {'algorithm': 'm.megolm.v1.aes-sha2', 'ciphertext': 'x'},
};

Map<String, dynamic> _peerLeave(int ts) => {
  'id': r'$leave',
  'sender_id': '@peer:localhost',
  'body': '',
  'message_type': '',
  'event_type': 'm.room.member',
  'origin_server_ts': ts,
  'content': {'membership': 'leave'},
};

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  final now = DateTime.now().millisecondsSinceEpoch;

  Future<String> rowText(WidgetTester tester, BCRoom room) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final all = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .toList();
    return all.join(' | ');
  }

  final noMessages = L10nEn().noMessagesYet;
  final timeLabel = RegExp(r'\d{1,2}:\d{2}');

  testWidgets('first sync: room whose tail event is undecryptable shows the '
      'encrypted text and the time of that event', (tester) async {
    final room = BCRoom.fromJson(
      _roomJson(latestEvent: _utd(now), latestTime: now),
    );
    final text = await rowText(tester, room);
    expect(text, isNot(contains(noMessages)));
    expect(text, contains(L10nEn().chatListUndecryptableNoKey));
    expect(text, matches(timeLabel));
  });

  testWidgets('first sync: empty limited timeline with a summary count shows '
      'the member count, not no-messages', (tester) async {
    final room = BCRoom.fromJson(_roomJson(members: 3));
    final text = await rowText(tester, room);
    expect(text, isNot(contains(noMessages)));
    expect(text, contains('3 members'));
  });

  testWidgets('quiet account: an empty first preview fetch is retried on its '
      'own and the row then shows the encrypted text and time', (tester) async {
    final backend = _QuietBackend(
      BCSyncResult('b1', rooms: [BCRoom.fromJson(_roomJson())]),
      [
        const [],
        [BCEvent.fromJson(_utd(now))],
      ],
    );
    final useCase = SyncUseCase(backend)..previewRetryMillis = 0;
    BCRoom? room;
    await tester.runAsync(() async {
      useCase.start();
      final deadline = DateTime.now().add(const Duration(seconds: 8));
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        room = useCase.store.byId('!g:localhost');
        if (room?.latestEvent != null) break;
      }
      useCase.stop();
    });
    expect(
      room?.latestEvent,
      isNotNull,
      reason: 'preview never hydrated after ${backend.messageCalls} fetches',
    );
    final text = await rowText(tester, room!);
    expect(text, isNot(contains(noMessages)));
    expect(text, contains(L10nEn().chatListUndecryptableNoKey));
    expect(text, matches(timeLabel));
  });

  testWidgets('stale room: the peer left (newest event is the leave), the '
      'older events are undecryptable: row ends on the encrypted text with '
      'a time, not an empty text or no-messages', (tester) async {
    final room = BCRoom.fromJson(
      _roomJson(latestEvent: _peerLeave(now), latestTime: now, members: 1),
    );
    final backend = _QuietBackend(BCSyncResult('b1', rooms: [room]), [
      [BCEvent.fromJson(_peerLeave(now)), BCEvent.fromJson(_utd(now - 5000))],
    ]);
    final useCase = SyncUseCase(backend)..previewRetryMillis = 0;
    BCRoom? got;
    await tester.runAsync(() async {
      useCase.start();
      final deadline = DateTime.now().add(const Duration(seconds: 8));
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        got = useCase.store.byId('!g:localhost');
        if (got?.latestEvent?.eventType == 'm.room.encrypted') break;
      }
      useCase.stop();
    });
    expect(
      got?.latestEvent?.eventType,
      'm.room.encrypted',
      reason: 'preview stayed on ${got?.latestEvent?.eventType}',
    );
    final text = await rowText(tester, got!);
    expect(text, isNot(contains(noMessages)));
    expect(text, contains(L10nEn().chatListUndecryptableNoKey));
    expect(text, matches(timeLabel));
  });

  // A state event is no preview, but an own join still lifts the room in the
  // list, and a peer's leave keeps the message preview already shown.
  test('own join still bumps order; peer leave keeps the shown preview', () {
    const id = '!o:localhost';
    BCEvent ev(String eid, String sender, String type, int ts) => BCEvent(eid,
        senderId: sender,
        eventType: type,
        messageType: type == 'm.room.message' ? 'm.text' : null,
        body: type == 'm.room.message' ? 'hi' : null,
        originServerTs: ts);
    final store = RoomStore(ownUserId: () => '@me:localhost');
    final msg = ev(r'$m', '@peer:localhost', 'm.room.message', 1000);
    store.merge([
      BCRoom(id,
          membership: BCMembership.join, latestEvent: msg, latestEventTime: 1000),
    ]);
    store.merge([
      BCRoom(id,
          membership: BCMembership.join,
          latestEvent: ev(r'$l', '@peer:localhost', 'm.room.member', 2000),
          latestEventTime: 2000),
    ]);
    var r = store.byId(id)!;
    expect(r.latestEvent?.id, r'$m', reason: 'peer leave replaced the preview');
    expect(r.activityTime, 1000, reason: 'peer leave must not bump the room');
    store.merge([
      BCRoom(id,
          membership: BCMembership.join,
          latestEvent: ev(r'$j', '@me:localhost', 'm.room.member', 3000),
          latestEventTime: 3000),
    ]);
    r = store.byId(id)!;
    expect(r.activityTime, 3000, reason: 'own join no longer bumps the room');
    expect(r.latestEvent?.id, r'$m');
  });
}
