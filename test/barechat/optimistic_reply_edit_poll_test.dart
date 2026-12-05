// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-087: edit, reply, thread reply and poll appear at once, before the
// server answers; a failure reverts or takes the bubble back.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!opt:localhost';

class _FakeBackend implements MatrixBackend {
  Completer<String?> editGate = Completer<String?>();
  Completer<String?> replyGate = Completer<String?>();
  Completer<String?> messageGate = Completer<String?>();
  Completer<String?> pollGate = Completer<String?>();
  Completer<List<BCUser>>? membersGate;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async => const [];

  @override
  Future<List<BCUser>> getMembers(String roomId) =>
      membersGate?.future ?? Future.value(const <BCUser>[]);

  @override
  Future<Map<String, dynamic>> resolveMentions(
    String text,
    List<BCUser> members,
  ) async => {'user_ids': <String>[], 'unmatched': <String>[]};

  @override
  Future<String?> sendEdit(
    String roomId,
    String eventId,
    String newBody, {
    String? msgtype,
    String? mentionsJson,
    String? originalContentJson,
  }) => editGate.future;

  @override
  Future<String?> sendReply(
    String roomId,
    String replyToEventId,
    String body, {
    String? mentionsJson,
  }) => replyGate.future;

  @override
  Future<String?> sendMessage(String roomId, String body, {String? sendToken}) =>
      messageGate.future;

  @override
  Future<String?> sendCallEvent(
    String roomId,
    String eventType,
    String contentJson,
  ) => pollGate.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _orig() => BCEvent(
  r'$orig',
  senderId: '@me:localhost',
  body: 'old body',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
);

BCEvent _bobMsg() => BCEvent(
  r'$bob',
  senderId: '@bob:localhost',
  body: 'hello',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
);

String? _replyTo(BCEvent e) {
  final rel = e.content?['m.relates_to'] as Map?;
  return (rel?['m.in_reply_to'] as Map?)?['event_id'] as String?;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  late _FakeBackend b;
  late ChatController c;
  setUp(() {
    b = _FakeBackend();
    BareChatBackend.injectTestBackend(b);
    c = ChatController(_roomId, BareChatBackend());
  });
  tearDown(() => c.dispose());

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('edit: new body shows while sendEdit is pending', () async {
    c.events = [_orig()];
    c.startEdit(c.events.first);
    final done = c.sendText('new body');
    await settle();
    expect(c.events.single.id, r'$orig');
    expect(c.events.single.body, 'new body');
    expect(c.events.single.isEdited, isTrue);
    b.editGate.complete(null);
    await done;
    expect(c.events.single.body, 'new body');
    expect(c.composerSendError, isNull);
  });

  test('edit: a failed sendEdit puts the old body back', () async {
    c.events = [_orig()];
    c.startEdit(c.events.first);
    final done = c.sendText('new body');
    await settle();
    expect(c.events.single.body, 'new body');
    b.editGate.completeError(StateError('refused'));
    await done;
    expect(c.events.single.body, 'old body');
    expect(c.events.single.isEdited, isFalse);
    expect(c.composerSendError, isA<StateError>());
    expect(c.editing?.id, r'$orig');
  });

  test('reply: bubble with the relation is at index 0 while pending, then '
      'takes the real id and a sync copy does not duplicate it', () async {
    c.events = [_bobMsg()];
    c.startReply(c.events.first);
    final done = c.sendText('my reply');
    await settle();
    expect(c.events.length, 2);
    final tmp = c.events.first;
    expect(tmp.body, 'my reply');
    expect(tmp.status, BCEventStatus.sending);
    expect(_replyTo(tmp), r'$bob');
    expect(c.replyTo, isNull);
    b.replyGate.complete(r'$real');
    await done;
    expect(c.events.length, 2);
    expect(c.events.first.id, r'$real');
    expect(c.events.first.status, BCEventStatus.sent);
    expect(_replyTo(c.events.first), r'$bob');
    // a later sync tick delivering the same id
    final merged = mergeIncomingEvents(
      c.events,
      [
        BCEvent(
          r'$real',
          senderId: '@me:localhost',
          body: 'my reply',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: 1700000001000,
        ),
      ],
      myUserId: '@me:localhost',
    );
    expect(merged.where((e) => e.body == 'my reply').length, 1);
  });

  test('reply: a sync copy that arrives before the send returns absorbs the '
      'temp bubble', () async {
    c.events = [_bobMsg()];
    c.startReply(c.events.first);
    final done = c.sendText('my reply');
    await settle();
    final merged = mergeIncomingEvents(
      c.events,
      [
        BCEvent(
          r'$real',
          senderId: '@me:localhost',
          body: 'my reply',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: 1700000001000,
        ),
      ],
      myUserId: '@me:localhost',
    );
    expect(merged.where((e) => e.body == 'my reply').length, 1);
    b.replyGate.complete(r'$real');
    await done;
  });

  test('reply: failure removes the bubble, restores replyTo, sets the '
      'error', () async {
    c.events = [_bobMsg()];
    c.startReply(c.events.first);
    final done = c.sendText('my reply');
    await settle();
    expect(c.events.length, 2);
    b.replyGate.completeError(StateError('refused'));
    await done;
    expect(c.events.map((e) => e.id), [r'$bob']);
    expect(c.replyTo?.id, r'$bob');
    expect(c.composerSendError, isA<StateError>());
  });

  test('reply with mentions: bubble is there while the members read is '
      'pending', () async {
    b.membersGate = Completer<List<BCUser>>();
    c.events = [_bobMsg()];
    c.startReply(c.events.first);
    final done = c.sendText('hi @bob');
    await settle();
    await settle();
    expect(c.events.first.body, 'hi @bob');
    expect(c.events.first.status, BCEventStatus.sending);
    expect(_replyTo(c.events.first), r'$bob');
    b.membersGate!.complete(const []);
    await settle();
    b.replyGate.complete(r'$real');
    await done;
    expect(c.events.first.id, r'$real');
  });

  test('thread reply: bubble while pending; failure removes it and '
      'rethrows', () async {
    c.events = [_bobMsg()];
    final f = c.sendThreadReply(r'$bob', r'$bob', 'in thread');
    final thrown = expectLater(f, throwsA(isA<StateError>()));
    await settle();
    expect(c.events.length, 2);
    final tmp = c.events.first;
    expect(tmp.body, 'in thread');
    expect(tmp.status, BCEventStatus.sending);
    expect((tmp.content?['m.relates_to'] as Map)['rel_type'], 'm.thread');
    b.messageGate.completeError(StateError('refused'));
    await thrown;
    expect(c.events.map((e) => e.id), [r'$bob']);
  });

  test('thread reply: success swaps to the real id and returns it', () async {
    c.events = [_bobMsg()];
    final f = c.sendThreadReply(r'$bob', r'$bob', 'in thread');
    await settle();
    b.messageGate.complete(r'$t1');
    expect(await f, r'$t1');
    expect(c.events.length, 2);
    expect(c.events.first.id, r'$t1');
    expect(c.events.first.status, BCEventStatus.sent);
  });

  test('poll: m.poll.start bubble while pending; failure removes it and '
      'rethrows', () async {
    final f = c.createPoll('Lunch?', ['yes', 'no']);
    final thrown = expectLater(f, throwsA(isA<StateError>()));
    await settle();
    expect(c.events.length, 1);
    expect(c.events.first.eventType, 'm.poll.start');
    expect(c.events.first.status, BCEventStatus.sending);
    b.pollGate.completeError(StateError('refused'));
    await thrown;
    expect(c.events, isEmpty);
  });

  test('poll: success swaps to the real id once', () async {
    final f = c.createPoll('Lunch?', ['yes', 'no']);
    await settle();
    expect(c.events.length, 1);
    b.pollGate.complete(r'$poll1');
    expect(await f, r'$poll1');
    expect(c.events.length, 1);
    expect(c.events.first.id, r'$poll1');
    expect(c.events.first.eventType, 'm.poll.start');
  });
}
