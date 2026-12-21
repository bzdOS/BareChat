// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An open chat keeps merging live sync after the user's own reaction send,
// whatever order the reaction's echo and the peer's next message arrive in.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!live:localhost';
const _me = '@me:localhost';
const _peer = '@peer:localhost';

class _FakeBackend implements MatrixBackend {
  final send = Completer<void>();
  List<BCSyncResult?> pollResults = const [];
  int _poll = 0;

  @override
  String? get userId => _me;

  @override
  Future<void> sendReaction(String roomId, String eventId, String reaction) =>
      send.future;

  bool redactThrows = false;
  final redacted = <String>[];

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) {
    redacted.add(eventId);
    if (redactThrows) throw StateError('redact failed synchronously');
    return Future<void>.value();
  }

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async =>
      _poll >= pollResults.length ? null : pollResults[_poll++];

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async =>
      const {'read_up_to_event_id': null};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _reaction({String type = 'm.reaction'}) => {
  'id': r'$react1',
  'sender_id': _me,
  'event_type': type,
  'origin_server_ts': 1700000001000,
  'content': {
    'm.relates_to': {
      'rel_type': 'm.annotation',
      'event_id': r'$a',
      'key': '👍',
    },
  },
};

Map<String, dynamic> _msg(String id, int ts) => {
  'id': id,
  'sender_id': _peer,
  'event_type': 'm.room.message',
  'message_type': 'm.text',
  'body': 'del-$id',
  'origin_server_ts': ts,
};

BCSyncResult _tick(String batch, List<Map<String, dynamic>> evs) {
  final dynamic room = BCRoom.fromJson({'id': _roomId, 'new_events': evs});
  return BCSyncResult(batch, rooms: [room as BCRoom]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  Future<void> scenario(
    WidgetTester tester, {
    required bool sendReturnsFirst,
    required List<List<Map<String, dynamic>>> ticks,
  }) async {
    final b = _FakeBackend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    c.events = [
      BCEvent(
        r'$a',
        senderId: _peer,
        body: 'hi',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1700000000000,
      ),
    ];
    final on = c.toggleReaction(r'$a', '👍');
    await tester.pump();
    if (sendReturnsFirst) {
      b.send.complete();
      await on;
    }
    b.pollResults = [
      for (var i = 0; i < ticks.length; i++) _tick('b$i', ticks[i]),
    ];
    await BareChatBackend().startSync();
    addTearDown(() => BareChatBackend().stopSync());
    // SyncUseCase drains one poll on start, then falls back to a 2s safety
    // timer when no wake source is present (prod: Rust wake; this fake has none).
    await tester.pump(const Duration(milliseconds: 2100));
    for (var i = 1; i < ticks.length; i++) {
      await tester.pump(const Duration(milliseconds: 2100));
    }
    if (!sendReturnsFirst) {
      b.send.complete();
      await on;
    }
    expect(c.groupedReactions()[r'$a']?.map((e) => e.id), [r'$react1']);
    expect(c.events.map((e) => e.id), contains(r'$m2'));
    BareChatBackend().stopSync();
    c.dispose();
  }

  for (final first in [true, false]) {
    final tag = first ? 'send returned first' : 'echo before send returned';
    testWidgets('echo then peer message ($tag)', (tester) async {
      await scenario(
        tester,
        sendReturnsFirst: first,
        ticks: [
          [_reaction()],
          [_msg(r'$m2', 1700000002000)],
        ],
      );
    });
    testWidgets('echo and peer message in one tick ($tag)', (tester) async {
      await scenario(
        tester,
        sendReturnsFirst: first,
        ticks: [
          [_reaction(), _msg(r'$m2', 1700000002000)],
        ],
      );
    });
    testWidgets('peer message then echo ($tag)', (tester) async {
      await scenario(
        tester,
        sendReturnsFirst: first,
        ticks: [
          [_msg(r'$m2', 1700000002000)],
          [_reaction()],
        ],
      );
    });
    testWidgets('echo undecrypted then decrypted, then peer ($tag)', (
      tester,
    ) async {
      await scenario(
        tester,
        sendReturnsFirst: first,
        ticks: [
          [_reaction(type: 'm.room.encrypted')],
          [_reaction()],
          [_msg(r'$m2', 1700000002000)],
        ],
      );
    });
  }

  for (final throws in [false]) {
    testWidgets('double tap while pending, echo + peer in one tick (redact '
        'throws: $throws)', (tester) async {
      final b = _FakeBackend()..redactThrows = throws;
      BareChatBackend.injectTestBackend(b);
      final c = ChatController(_roomId, BareChatBackend());
      c.events = [
        BCEvent(
          r'$a',
          senderId: _peer,
          body: 'hi',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: 1700000000000,
        ),
      ];
      final on = c.toggleReaction(r'$a', '👍');
      await tester.pump();
      await c.toggleReaction(r'$a', '👍');
      b.send.complete();
      await on;
      b.pollResults = [
        _tick('b0', [_reaction(), _msg(r'$m2', 1700000002000)]),
        _tick('b1', [_msg(r'$m3', 1700000003000)]),
      ];
      await BareChatBackend().startSync();
      addTearDown(() => BareChatBackend().stopSync());
      await tester.pump(const Duration(milliseconds: 1300));
      await tester.pump(const Duration(milliseconds: 1300));
      expect(b.redacted, [r'$react1']);
      expect(c.events.map((e) => e.id), contains(r'$m2'));
      expect(c.events.map((e) => e.id), contains(r'$m3'));
      BareChatBackend().stopSync();
      c.dispose();
    });
  }
}
