// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-084: a reaction removed while its send is in flight is redacted
// once its server copy arrives, and never shows again.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/finders.g.dart';

const _roomId = '!react:localhost';
const _me = '@me:localhost';

class _FakeBackend implements MatrixBackend {
  final send = Completer<void>();
  final redacted = <String>[];
  bool redactFails = false;
  List<BCSyncResult?> pollResults = const [];
  int _poll = 0;

  @override
  String? get userId => _me;

  @override
  Future<void> sendReaction(String roomId, String eventId, String reaction) =>
      send.future;

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    if (redactFails) throw Exception('rejected');
    redacted.add(eventId);
  }

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async =>
      _poll >= pollResults.length ? null : pollResults[_poll++];

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _echo() {
  final dynamic room = BCRoom.fromJson({
    'id': _roomId,
    'new_events': [
      {
        'id': r'$react1',
        'sender_id': _me,
        'event_type': 'm.reaction',
        'origin_server_ts': 1700000001000,
        'content': {
          'm.relates_to': {
            'rel_type': 'm.annotation',
            'event_id': r'$a',
            'key': '👍',
          },
        },
      },
    ],
  });
  return BCSyncResult('b1', rooms: [room as BCRoom]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('toggle on, off before the send lands: echo is redacted, not shown',
      (tester) async {
    final b = _FakeBackend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    c.events = [
      BCEvent(
        r'$a',
        senderId: '@peer:localhost',
        body: 'hi',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1700000000000,
      ),
    ];

    final on = c.toggleReaction(r'$a', '👍');
    await tester.pump();
    expect(c.groupedReactions()[r'$a'], hasLength(1));
    expect(await c.toggleReaction(r'$a', '👍'), isFalse);
    expect(c.groupedReactions()[r'$a'] ?? const [], isEmpty);

    b.send.complete();
    await on;
    b.pollResults = [_echo()];
    await BareChatBackend().startSync();
    addTearDown(() => BareChatBackend().stopSync());
    await tester.pump(const Duration(milliseconds: 1300));

    expect(b.redacted, [r'$react1']);
    expect(c.groupedReactions()[r'$a'] ?? const [], isEmpty);
    expect(c.events.where((e) => e.id == r'$react1'), isEmpty);
    BareChatBackend().stopSync();
    c.dispose();
  });

  testWidgets('a reaction that was not cancelled is kept and not redacted',
      (tester) async {
    final b = _FakeBackend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    c.events = [
      BCEvent(
        r'$a',
        senderId: '@peer:localhost',
        body: 'hi',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1700000000000,
      ),
    ];
    final on = c.toggleReaction(r'$a', '👍');
    b.send.complete();
    await on;
    b.pollResults = [_echo()];
    await BareChatBackend().startSync();
    addTearDown(() => BareChatBackend().stopSync());
    await tester.pump(const Duration(milliseconds: 1300));
    expect(b.redacted, isEmpty);
    expect(c.groupedReactions()[r'$a']?.map((e) => e.id), [r'$react1']);
    BareChatBackend().stopSync();
    c.dispose();
  });

  List<BCEvent> one() => [
    BCEvent(
      r'$a',
      senderId: '@peer:localhost',
      body: 'hi',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: 1700000000000,
    ),
  ];

  testWidgets('shown at once, sent on the answer, never twice after the sync', (
    tester,
  ) async {
    final b = _FakeBackend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend())..events = one();
    final on = c.toggleReaction(r'$a', '👍');
    expect(c.groupedReactions()[r'$a'], hasLength(1));
    expect(c.groupedReactions()[r'$a']!.single.status, BCEventStatus.sending);
    b.send.complete();
    await on;
    expect(c.groupedReactions()[r'$a']!.single.status, BCEventStatus.sent);
    b.pollResults = [_echo()];
    await BareChatBackend().startSync();
    addTearDown(() => BareChatBackend().stopSync());
    await tester.pump(const Duration(milliseconds: 1300));
    expect(c.groupedReactions()[r'$a']!.map((e) => e.id), [r'$react1']);
    BareChatBackend().stopSync();
    c.dispose();
  });

  testWidgets('taken off after the answer but before the sync: redacted', (
    tester,
  ) async {
    final b = _FakeBackend()..send.complete();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend())..events = one();
    await c.toggleReaction(r'$a', '👍');
    expect(await c.toggleReaction(r'$a', '👍'), isFalse);
    expect(c.groupedReactions()[r'$a'] ?? const [], isEmpty);
    b.pollResults = [_echo()];
    await BareChatBackend().startSync();
    addTearDown(() => BareChatBackend().stopSync());
    await tester.pump(const Duration(milliseconds: 1300));
    expect(b.redacted, [r'$react1']);
    expect(c.groupedReactions()[r'$a'] ?? const [], isEmpty);
    BareChatBackend().stopSync();
    c.dispose();
  });

  testWidgets('a refused removal of a reaction in flight brings it back', (
    tester,
  ) async {
    final b = _FakeBackend()
      ..send.complete()
      ..redactFails = true;
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend())..events = one();
    final errors = <Object>[];
    await c.toggleReaction(r'$a', '👍');
    await c.toggleReaction(r'$a', '👍', onError: errors.add);
    b.pollResults = [_echo()];
    await BareChatBackend().startSync();
    addTearDown(() => BareChatBackend().stopSync());
    await tester.pump(const Duration(milliseconds: 1300));
    expect(errors, hasLength(1));
    expect(c.groupedReactions()[r'$a']?.map((e) => e.id), [r'$react1']);
    BareChatBackend().stopSync();
    c.dispose();
  });

  testWidgets('a refused removal is said, and the reaction stays', (
    tester,
  ) async {
    final b = _FakeBackend()..redactFails = true;
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend())
      ..events = [
        ...one(),
        BCEvent(
          r'$react1',
          senderId: _me,
          eventType: 'm.reaction',
          originServerTs: 1700000001000,
          content: {
            'm.relates_to': {
              'rel_type': 'm.annotation',
              'event_id': r'$a',
              'key': '👍',
            },
          },
        ),
      ];
    final errors = <Object>[];
    await c.toggleReaction(r'$a', '👍', onError: errors.add);
    expect(errors, hasLength(1));
    expect(c.groupedReactions()[r'$a'], hasLength(1));
    c.dispose();
  });

  testWidgets('one own reaction is named "You", not also by own name', (
    tester,
  ) async {
    BareChatBackend.injectTestBackend(_FakeBackend());
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCMessageBubble(
            event: one().single,
            roomId: _roomId,
            outgoing: false,
            onDelete: () {},
            resolveMxc: (u) => u,
            onReact: (_) {},
            reactions: [
              BCEvent(
                r'$react1',
                senderId: _me,
                eventType: 'm.reaction',
                content: {
                  'm.relates_to': {'event_id': r'$a', 'key': '👍'},
                },
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final label = tester.getSemantics(ChatFinders.reactionChip).label;
    expect(label, startsWith('You reacted 👍 —'));
    expect(label, isNot(contains('You and')));
  });
}
