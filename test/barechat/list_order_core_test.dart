// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// purpose: REQ-CORE-LISTORDER-001 — the order of thread replies, of an edit's
//   versions and of the most-active-senders ranking is the Rust core's
//   (barechat_order_events / barechat_top_senders), not a sort in Dart. These
//   are behaviour tests: they feed unordered events through the Dart entry
//   points and read the result. (The thread screen's merge of fetched and local
//   replies is covered in thread_view_server_replies_test.dart.)
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

BCEvent _reply(String id, int ts, String root) => BCEvent(
  id,
  senderId: '@a:x',
  body: id,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
  content: {
    'm.relates_to': {'rel_type': 'm.thread', 'event_id': root},
  },
);

BCEvent _edit(String id, String target, int ts, String body) => BCEvent(
  id,
  senderId: '@a:x',
  body: '* $body',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
  content: {
    'm.relates_to': {'rel_type': 'm.replace', 'event_id': target},
    'm.new_content': {'body': body, 'msgtype': 'm.text'},
  },
);

const _roomId = '!senders:localhost';

BCEvent _msg(String id, String sender, {String type = 'm.room.message'}) =>
    BCEvent(
      id,
      senderId: sender,
      body: id,
      messageType: 'm.text',
      eventType: type,
      originServerTs: 1700000000000 + id.length,
    );

class _Backend implements MatrixBackend {
  _Backend(this.events);
  final List<BCEvent> events;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(events, end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Design', memberCount: 4);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(_roomId, name: 'Design', memberCount: 4),
  ];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('groupThreadReplies orders by the core', () {
    test('each thread oldest first, ties keep list order, others skipped', () {
      final g = groupThreadReplies([
        _reply('b3', 30, 'T1'),
        _reply('b1', 10, 'T1'),
        _reply('c2', 20, 'T2'),
        _reply('b2a', 20, 'T1'),
        _reply('b2b', 20, 'T1'),
        _reply('c1', 5, 'T2'),
        BCEvent('plain', originServerTs: 1),
      ]);
      expect(g.keys.toSet(), {'T1', 'T2'});
      expect([for (final e in g['T1']!) e.id], ['b1', 'b2a', 'b2b', 'b3']);
      expect([for (final e in g['T2']!) e.id], ['c1', 'c2']);
    });
  });

  group('applyEdits orders an edit history by the core', () {
    test('versions are original, then edits oldest first', () {
      final original = BCEvent(
        'o',
        senderId: '@a:x',
        body: 'v0',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1,
      );
      // newest-first list, with the edits out of order
      final out = applyEdits(
        [_edit('e2', 'o', 30, 'v2'), _edit('e3', 'o', 40, 'v3'), original, _edit('e1', 'o', 20, 'v1')]
            .toList(),
        eraseLocal: false,
        myUserId: '@me:x',
      );
      expect(out.length, 1);
      final history = out.single.editHistory;
      expect([for (final h in history) h['id']], ['o', 'e1', 'e2', 'e3']);
      expect(out.single.body, 'v3');
    });
  });

  group('the core ranks senders', () {
    test('count desc, first seen wins a tie, cap, own/reaction/typeless skipped', () {
      final r = RustSdkBackend.topSenders([
        for (final s in ['@z:x', '@a:x', '@a:x', '@z:x', '@m:x', '@me:x', '@me:x', '@me:x'])
          {'sender': s, 'event_type': 'm.room.message', 'message_type': 'm.text'},
        {'sender': '@m:x', 'event_type': 'm.reaction', 'message_type': 'm.text'},
        {'sender': '@m:x', 'event_type': 'm.room.message', 'message_type': null},
      ], '@me:x');
      expect(r, [('@z:x', 2), ('@a:x', 2), ('@m:x', 1)]);
      expect(RustSdkBackend.topSenders([], '@me:x'), isEmpty);
      expect(
        RustSdkBackend.topSenders([
          {'sender': '@a:x', 'event_type': 'm.room.message', 'message_type': 'm.text'},
          {'sender': '@b:x', 'event_type': 'm.room.message', 'message_type': 'm.text'},
        ], '', limit: 1),
        [('@a:x', 1)],
      );
    });
  });

  group('the room-options menu names the busiest senders', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await initializeDateFormatting();
    });
    tearDown(BareChatBackend.resetBackend);

    testWidgets('most messages first, a tie goes to the sender met first', (tester) async {
      // newest first, the timeline's own order
      BareChatBackend.injectTestBackend(
        _Backend([
          _msg('e10', '@dave:localhost'),
          _msg('e9', '@carol:localhost'),
          _msg('e8', '@bob:localhost'),
          _msg('e7', '@bob:localhost'),
          _msg('e6', '@carol:localhost'),
          _msg('e5', '@me:localhost'),
          _msg('e4', '@me:localhost'),
          _msg('e3', '@me:localhost'),
          _msg('e2', '@bob:localhost', type: 'm.reaction'),
          _msg('e1', '@dave:localhost'),
        ]),
      );
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCChatView(roomId: _roomId),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      await tester.tap(find.byTooltip('Room options'));
      await tester.pumpAndSettle();
      // dave 2 (e10 seen first), carol 2, bob 2 (reaction not counted: 2); me never.
      expect(find.text('Most active: dave (2) · carol (2) · bob (2)'), findsOneWidget);
    });
  });
}
