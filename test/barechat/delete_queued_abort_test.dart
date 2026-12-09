// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_DELETE_QUEUED_ABORT_TEST
// purpose: Deleting an own message that is still in the core's send queue
//   asks the core to abort it, and the bubble follows the core's answer.
// intent: Before, such a delete returned false and kept the bubble, because
//   nothing could take a request out of the queue. aborted and not_found
//   remove the bubble (no redact: no server event), already_sent and an error
//   keep it. not_found (the send was confirmed just before the abort) redacts
//   the confirmed copy with the same txn, or keeps the bubble and fails. A temp- bubble whose send ended queued is aborted by the txn the
//   send reported.
// END_DELETE_QUEUED_ABORT_TEST
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';
const _me = '@me:localhost';

class _Backend implements MatrixBackend {
  String outcome = 'aborted';
  bool throws = false;
  final aborts = <List<String>>[];
  final redacted = <String>[];
  Completer<String?>? gate;

  @override
  String? get userId => _me;

  @override
  Future<String> abortPendingSend(String roomId, String txnId) async {
    aborts.add([roomId, txnId]);
    if (throws) throw Exception('core down');
    return outcome;
  }

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    redacted.add(eventId);
  }

  Future<String?> sendTextMessage(String roomId, String text) =>
      gate?.future ?? Future<String?>.error(const MessageQueuedException('txn-q'));

  @override
  Future<String?> sendMessage(String roomId, String contentJson, {String? sendToken}) =>
      sendTextMessage(roomId, contentJson);

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _echo() => BCEvent(
      'queued-txn1',
      senderId: _me,
      body: 'later',
      messageType: 'm.text',
      originServerTs: 1700000000000,
      status: BCEventStatus.queued,
    );

Future<(_Backend, ChatController)> _open() async {
  final b = _Backend();
  BareChatBackend.injectTestBackend(b);
  final c = ChatController(_roomId, BareChatBackend());
  addTearDown(c.dispose);
  c.events = [_echo()];
  return (b, c);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  test('aborted: true, bubble gone, no redact, txn taken from the id', () async {
    final (b, c) = await _open();
    expect(await c.deleteMessage(c.events.single), isTrue);
    expect(b.aborts, [
      [_roomId, 'txn1'],
    ]);
    expect(b.redacted, isEmpty);
    expect(c.events, isEmpty);
  });

  test('already_sent, twin arrives after the old 10 s bound: redacted, not lost',
      () async {
    // Slow homeserver (sync rounds of 50 s seen): the confirmed copy lands
    // well after the old 10 s wait. Delete used to give up and leave it.
    final (b, c) = await _open();
    b.outcome = 'already_sent';
    final deleting = c.deleteMessage(c.events.single);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(b.redacted, isEmpty);
    c.events = [
      BCEvent(
        r'$late1',
        senderId: _me,
        body: 'later',
        messageType: 'm.text',
        originServerTs: 1700000000000,
        transactionId: 'txn1',
      ),
      ...c.events,
    ];
    c.notifyListeners();
    expect(await deleting, isTrue);
    expect(b.redacted, [r'$late1']);
    expect(c.events.any((e) => e.id == 'queued-txn1'), isFalse);
  });

  test('already_sent, twin arrives already redacted by the core: true, no second redact',
      () async {
    // A send deleted while in flight: the core's own redaction reached the
    // server first, the twin shows up redacted. Waiting for an unredacted
    // twin used to run the full bound and report the delete as failed.
    final (b, c) = await _open();
    b.outcome = 'already_sent';
    ChatController.abortRaceWait = const Duration(seconds: 2);
    addTearDown(() => ChatController.abortRaceWait = const Duration(seconds: 90));
    final deleting = c.deleteMessage(c.events.single);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    c.events = [
      BCEvent(
        r'$gone1',
        senderId: _me,
        body: '',
        messageType: 'm.text',
        originServerTs: 1700000000000,
        transactionId: 'txn1',
        redacted: true,
      ),
      ...c.events,
    ];
    c.notifyListeners();
    expect(await deleting, isTrue);
    expect(b.redacted, isEmpty);
    expect(c.events.any((e) => e.id == 'queued-txn1'), isFalse);
  });

  test('in-flight delete ending queued, late twin: redacted, no plain copy',
      () async {
    final b = _Backend()..gate = Completer<String?>();
    BareChatBackend.injectTestBackend(b);
    b.outcome = 'not_found';
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    final sending = c.sendText('racing late');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final deleting = c.deleteMessage(c.events.single);
    b.gate!.completeError(const MessageQueuedException('txn-late'));
    await sending;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(c.events.where((e) => !e.redacted && e.body == 'racing late'),
        isEmpty, reason: 'label stays while the confirmed copy is awaited');
    c.events = [
      BCEvent(
        r'$late2',
        senderId: _me,
        body: 'racing late',
        messageType: 'm.text',
        originServerTs: 1700000000000,
        transactionId: 'txn-late',
      ),
      ...c.events,
    ];
    c.notifyListeners();
    expect(await deleting, isTrue);
    expect(b.redacted, [r'$late2']);
    expect(c.events.where((e) => !e.redacted && e.body == 'racing late'),
        isEmpty);
  });

  test('already_sent, no twin ever: false, bubble kept', () async {
    final (b, c) = await _open();
    b.outcome = 'already_sent';
    final old = ChatController.abortRaceWait;
    ChatController.abortRaceWait = const Duration(milliseconds: 100);
    addTearDown(() => ChatController.abortRaceWait = old);
    expect(await c.deleteMessage(c.events.single), isFalse);
    expect(b.aborts, hasLength(1));
    expect(b.redacted, isEmpty);
    expect(c.events.single.id, 'queued-txn1');
  });

  test('not_found, twin with the same txn arrives: one redact of the real id',
      () async {
    final (b, c) = await _open();
    b.outcome = 'not_found';
    final deleting = c.deleteMessage(c.events.single);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(b.redacted, isEmpty);
    c.events = [
      BCEvent(
        r'$real1',
        senderId: _me,
        body: 'later',
        messageType: 'm.text',
        originServerTs: 1700000000000,
        transactionId: 'txn1',
      ),
      ...c.events,
    ];
    c.notifyListeners();
    expect(await deleting, isTrue);
    expect(b.redacted, [r'$real1']);
    expect(c.events.any((e) => e.id == 'queued-txn1'), isFalse);
  });

  test('not_found, twin already present: one redact of the real id', () async {
    final (b, c) = await _open();
    b.outcome = 'not_found';
    c.events = [
      BCEvent(
        r'$real2',
        senderId: _me,
        body: 'later',
        messageType: 'm.text',
        originServerTs: 1700000000000,
        transactionId: 'txn1',
      ),
      ...c.events,
    ];
    expect(await c.deleteMessage(c.events.last), isTrue);
    expect(b.redacted, [r'$real2']);
  });

  test('not_found, no twin ever: no redact, bubble stays, false in the bound',
      () async {
    final (b, c) = await _open();
    b.outcome = 'not_found';
    final old = ChatController.abortRaceWait;
    ChatController.abortRaceWait = const Duration(milliseconds: 100);
    addTearDown(() => ChatController.abortRaceWait = old);
    expect(await c.deleteMessage(c.events.single), isFalse);
    expect(b.redacted, isEmpty);
    expect(c.events.single.id, 'queued-txn1');
  });

  test('backend throws: false, bubble kept', () async {
    final (b, c) = await _open();
    b.throws = true;
    expect(await c.deleteMessage(c.events.single), isFalse);
    expect(b.aborts, hasLength(1));
    expect(c.events.single.id, 'queued-txn1');
  });

  test('temp- bubble whose send ended queued is aborted by the reported txn',
      () async {
    final b = _Backend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    await c.sendText('offline text');
    final bubble = c.events.single;
    expect(bubble.id, startsWith('temp-'));
    expect(bubble.status, BCEventStatus.queued);

    expect(await c.deleteMessage(bubble), isTrue);
    expect(b.aborts, [
      [_roomId, 'txn-q'],
    ]);
    expect(b.redacted, isEmpty);
    expect(c.events, isEmpty);
  });

  test('delete pressed while the send is in flight, which then ends queued, '
      'aborts instead of only hiding the bubble', () async {
    final b = _Backend()..gate = Completer<String?>();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    final sending = c.sendText('racing');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final deleting = c.deleteMessage(c.events.single);
    await Future<void>.delayed(Duration.zero);
    expect(b.aborts, isEmpty);

    b.gate!.completeError(const MessageQueuedException('txn-race'));
    await sending;
    expect(await deleting, isTrue);
    expect(b.aborts, [
      [_roomId, 'txn-race'],
    ]);
    expect(c.events, isEmpty);
  });

  test('temp- bubble with no known txn (failed send) is not aborted: false',
      () async {
    final b = _Backend()..gate = Completer<String?>();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    final sending = c.sendText('boom');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    b.gate!.completeError(Exception('hard failure'));
    await sending;
    final bubble = c.events.single;
    expect(await c.deleteMessage(bubble), isFalse);
    expect(b.aborts, isEmpty);
    expect(c.events.single.id, bubble.id);
  });
}
