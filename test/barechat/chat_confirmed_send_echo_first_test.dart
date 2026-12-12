// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An own event that is added to the timeline only once the send call has
// returned its id (a sticker, a location) must not appear twice when its sync
// copy reached the timeline first. Two rows with one id share a ValueKey and a
// GlobalKey in the message list; the Windows lane saw the accessibility tree
// of the window rebuilt on every frame after that, and its next steps failed.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!echo:localhost';
const _me = '@me:localhost';
const _stickerId = r'$sticker1';

BCEvent _text(String id, int ts) => BCEvent(
  id,
  senderId: '@peer:localhost',
  body: 'text $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
);

BCEvent _location(String id, int ts) => BCEvent(
  id,
  senderId: _me,
  body: '📍 Location',
  messageType: 'm.location',
  originServerTs: ts,
);

BCEvent _sticker(String id, int ts) => BCEvent(
  id,
  senderId: _me,
  eventType: 'm.sticker',
  body: 'Sticker',
  messageType: 'm.sticker',
  originServerTs: ts,
  content: {
    'url': 'mxc://localhost/sticker',
    'info': {'mimetype': 'image/png'},
  },
);

class _Backend implements MatrixBackend {
  /// The send call of a sticker returns when this completes.
  final answer = Completer<String?>();
  List<BCSyncResult?> pollResults = const [];
  int _poll = 0;

  @override
  String? get userId => _me;

  @override
  Future<Map<String, dynamic>?> prepareStickerMedia(
    String roomId,
    String mxcUrl,
  ) async => {
    'url': mxcUrl,
    'info': {'mimetype': 'image/png'},
  };

  // A plain double has no typed send: sendRoomEvent falls back to this.
  @override
  Future<String?> sendCallEvent(
    String roomId,
    String eventType,
    String contentJson,
  ) => answer.future;

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async =>
      _poll >= pollResults.length ? null : pollResults[_poll++];

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _tick(String batch, List<BCEvent> evs) => BCSyncResult(
  batch,
  rooms: [
    BCRoom(
      _roomId,
      name: 'Room',
      memberCount: 2,
      latestEvent: evs.isEmpty ? null : evs.first,
      latestEventTime: evs.isEmpty ? 0 : evs.first.originServerTs,
      newEvents: evs,
    ),
  ],
);

int _copies(ChatController c, String id) =>
    c.events.where((e) => e.id == id).length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  group('insertConfirmedOutgoing', () {
    test('puts an event that is not in the list at the head', () {
      final events = [_text(r'$b', 2000), _text(r'$a', 1000)];
      final inserted = insertConfirmedOutgoing(events, _sticker(_stickerId, 3));
      expect(inserted, isTrue);
      expect(events.map((e) => e.id), [_stickerId, r'$b', r'$a']);
    });

    test('leaves the list alone when its id is already there', () {
      final events = [
        _text(r'$b', 2000),
        _sticker(_stickerId, 1500),
        _text(r'$a', 1000),
      ];
      final inserted = insertConfirmedOutgoing(events, _sticker(_stickerId, 3));
      expect(inserted, isFalse);
      expect(events.map((e) => e.id), [r'$b', _stickerId, r'$a']);
    });
  });

  for (final echoFirst in [true, false]) {
    final tag = echoFirst ? 'sync copy first' : 'send answer first';
    testWidgets('sticker: one copy in the timeline ($tag)', (tester) async {
      final b = _Backend();
      BareChatBackend.injectTestBackend(b);
      final c = ChatController(_roomId, BareChatBackend());
      c.events = [_text(r'$a', 1000)];
      b.pollResults = [
        _tick('b0', [
          _sticker(_stickerId, DateTime.now().millisecondsSinceEpoch),
        ]),
      ];

      final sent = c.sendSticker('mxc://localhost/sticker');
      await tester.pump();
      if (!echoFirst) {
        b.answer.complete(_stickerId);
        await sent;
      }
      await BareChatBackend().startSync();
      await tester.pump(const Duration(milliseconds: 1300));
      // Echo first: the sync copy is in and the send call has not returned.
      final inBetween = _copies(c, _stickerId);
      if (echoFirst) {
        b.answer.complete(_stickerId);
        await sent;
      }
      await tester.pump(const Duration(milliseconds: 1300));

      final copies = _copies(c, _stickerId);
      final distinct = c.events.map((e) => e.id).toSet().length;
      final total = c.events.length;
      // Stopped before the expectations: a pending timer would fail the test
      // ahead of them.
      BareChatBackend().stopSync();
      c.dispose();
      expect(inBetween, 1);
      expect(copies, 1);
      expect(distinct, total, reason: 'no id may be in the timeline twice');
    });
  }

  for (final echoFirst in [true, false]) {
    final tag = echoFirst ? 'copy already in the list' : 'copy not in the list';
    test('addLocalEvent: one copy ($tag)', () {
      BareChatBackend.injectTestBackend(_Backend());
      final c = ChatController(_roomId, BareChatBackend());
      addTearDown(c.dispose);
      c.events = [
        if (echoFirst) _location(r'$location1', 2000),
        _text(r'$a', 1000),
      ];

      c.addLocalEvent(_location(r'$location1', 3000));

      expect(_copies(c, r'$location1'), 1);
      expect(c.events.length, 2);
    });
  }
}
