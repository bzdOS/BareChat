// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A text send that was given up on (a failure that is not a durably queued
// send, e.g. the zero-recipient-devices error of an encrypted room) must be
// shown as an `error` bubble, offer retry/discard, and survive reopening the
// room and restarting the app: before, the bubble lived in memory only and
// vanished when the room was reopened, taking the user's text with it.
import 'dart:async';

import 'package:barechat/barechat/app/failed_send_store.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements MatrixBackend {
  /// Called for every send; throw to fail, return an id to succeed.
  Future<String?> Function() onSend = () async => 'evt-real-id';
  List<BCEvent> historyEvents = <BCEvent>[];
  int sends = 0;

  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<String?> sendMessage(String roomId, String body, {String? sendToken}) {
    sends++;
    return onSend();
  }

  Future<String?> sendTextMessage(String roomId, String text) {
    sends++;
    return onSend();
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(List.of(historyEvents), end: '');
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _zero =
    'zero_recipient_devices: this message could not be shared with any other '
    "member's device in this room";

void main() {
  const roomId = '!enc:s.org';
  late _FakeBackend backend;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    backend = _FakeBackend();
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(BareChatBackend.resetBackend);

  ChatController open() {
    final c = ChatController(roomId, BareChatBackend());
    addTearDown(c.dispose);
    return c;
  }

  test('failed send shows an error bubble and is saved to disk', () async {
    backend.onSend = () async => throw Exception(_zero);
    final c = open();
    await c.sendText('do not lose me');
    expect(c.events, hasLength(1));
    expect(c.events.single.status, BCEventStatus.error);
    expect(canRetrySend(c.events.single), isTrue);
    final saved = await FailedSendStore.load('@me:localhost', roomId);
    expect(saved.map((f) => f.body), ['do not lose me']);
  });

  test('reopening the room restores the failed message as error', () async {
    backend.onSend = () async => throw Exception(_zero);
    await open().sendText('do not lose me');

    final reopened = open();
    await reopened.loadMessages();
    expect(reopened.events, hasLength(1));
    expect(reopened.events.single.body, 'do not lose me');
    expect(reopened.events.single.status, BCEventStatus.error);
  });

  test('retry that succeeds sends it and clears the saved copy', () async {
    backend.onSend = () async => throw Exception(_zero);
    await open().sendText('retry me');

    final c = open();
    await c.loadMessages();
    backend.onSend = () async => 'evt-after-retry';
    final before = backend.sends;
    await c.retrySend(c.events.single);
    expect(backend.sends, before + 1);
    expect(c.events.single.status, BCEventStatus.sent);
    expect(c.events.single.id, 'evt-after-retry');
    expect(await FailedSendStore.load('@me:localhost', roomId), isEmpty);

    final again = open();
    await again.loadMessages();
    expect(again.events, isEmpty);
  });

  test('retry that fails again keeps the message as error', () async {
    backend.onSend = () async => throw Exception(_zero);
    final c = open();
    await c.sendText('still failing');
    await c.retrySend(c.events.single);
    expect(c.events.single.status, BCEventStatus.error);
    expect(await FailedSendStore.load('@me:localhost', roomId), hasLength(1));
  });

  test('a send that returns no event id is an error, not endless sending',
      () async {
    backend.onSend = () async => null;
    final c = open();
    await c.sendText('no id');
    expect(c.events.single.status, BCEventStatus.error);
  });

  test('discard removes the bubble and the saved copy', () async {
    backend.onSend = () async => throw Exception(_zero);
    final c = open();
    await c.sendText('drop me');
    await c.discardFailedSend(c.events.single);
    expect(c.events, isEmpty);
    expect(await FailedSendStore.load('@me:localhost', roomId), isEmpty);
    final again = open();
    await again.loadMessages();
    expect(again.events, isEmpty);
  });

  test('a failure after the timeline was reloaded mid-send still shows',
      () async {
    final gate = Completer<String?>();
    backend.onSend = () => gate.future;
    final c = open();
    final sending = c.sendText('in flight');
    await Future<void>.delayed(Duration.zero);
    await c.loadMessages(); // replaces events wholesale, dropping the bubble
    expect(c.events, isEmpty);
    gate.completeError(Exception(_zero));
    await sending;
    expect(c.events, hasLength(1));
    expect(c.events.single.status, BCEventStatus.error);
    expect(c.events.single.body, 'in flight');
  });

  test('a queued send is not saved as failed', () async {
    backend.onSend = () async => throw const MessageQueuedException('t1');
    final c = open();
    await c.sendText('queued');
    expect(c.events.single.status, BCEventStatus.queued);
    expect(await FailedSendStore.load('@me:localhost', roomId), isEmpty);
  });

  test('the message text is never written to SharedPreferences', () async {
    backend.onSend = () async => throw Exception(_zero);
    await open().sendText('top secret words');
    final prefs = await SharedPreferences.getInstance();
    for (final k in prefs.getKeys()) {
      expect('$k=${prefs.get(k)}', isNot(contains('top secret words')));
    }
    // ...but it is in the secure storage, and a reopen still restores it.
    final secure = await const FlutterSecureStorage().readAll();
    expect(secure.values.join(), contains('top secret words'));
    final reopened = open();
    await reopened.loadMessages();
    expect(reopened.events.single.body, 'top secret words');
  });

  test('clearForUser drops that account only, in every room', () async {
    await FailedSendStore.add('@me:localhost', '!a:s',
        const FailedSend(id: 'x1', body: 'a', messageType: 'm.text', createdAtMs: 1));
    await FailedSendStore.add('@me:localhost', '!b:s',
        const FailedSend(id: 'x2', body: 'b', messageType: 'm.text', createdAtMs: 2));
    await FailedSendStore.add('@other:localhost', '!a:s',
        const FailedSend(id: 'x3', body: 'c', messageType: 'm.text', createdAtMs: 3));
    await FailedSendStore.clearForUser('@me:localhost');
    expect(await FailedSendStore.load('@me:localhost', '!a:s'), isEmpty);
    expect(await FailedSendStore.load('@me:localhost', '!b:s'), isEmpty);
    expect(await FailedSendStore.load('@other:localhost', '!a:s'), hasLength(1));
  });
}
