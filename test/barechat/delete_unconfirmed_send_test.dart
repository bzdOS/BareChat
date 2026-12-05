// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_DELETE_UNCONFIRMED_SEND_TEST
// purpose: Deleting a message that has no server event id yet never sends the
//   core a local id.
// intent: The core rejects a redact of anything but a $ id; the stub was then
//   undone and the text stayed. A temp- bubble shows the tombstone at once,
//   then waits for its real id; a queued- echo with no confirmed copy is
//   taken out of the send queue (the core's abort) before it is hidden; see
//   delete_queued_abort_test.dart for the other abort outcomes.
// END_DELETE_UNCONFIRMED_SEND_TEST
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
  final gate = Completer<String?>();
  final redacted = <String>[];
  List<Map<String, dynamic>> pending = [];
  final aborts = <String>[];

  @override
  Future<String> abortPendingSend(String roomId, String txnId) async {
    aborts.add(txnId);
    return 'aborted';
  }

  @override
  String? get userId => _me;

  Future<String?> sendTextMessage(String roomId, String text) => gate.future;

  @override
  Future<String?> sendMessage(String roomId, String contentJson, {String? sendToken}) => gate.future;

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    if (!eventId.startsWith(r'$')) throw Exception('invalid event id');
    redacted.add(eventId);
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      pending;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  test('delete of a temp- bubble waits for the send, then redacts the real '
      'id', () async {
    final b = _Backend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    final sending = c.sendText('gone');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final bubble = c.events.single;
    expect(bubble.id, startsWith('temp-'));

    final deleting = c.deleteMessage(bubble);
    await Future<void>.delayed(Duration.zero);
    expect(b.redacted, isEmpty);

    b.gate.complete(r'$real9');
    await sending;
    expect(await deleting, isTrue);
    expect(b.redacted, [r'$real9']);
    expect(c.events.single.id, r'$real9');
    expect(c.events.single.redacted, isTrue);
    expect((c.events.single.body ?? ''), isEmpty);
  });

  test('delete of a temp- bubble stubs the tombstone at once while the send '
      'stays pending', () async {
    final b = _Backend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    final sending = c.sendText('slow');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final bubble = c.events.single;

    final deleting = c.deleteMessage(bubble);
    await Future<void>.delayed(Duration.zero);
    // The send has not returned: the tombstone is already in — no live
    // bubble may keep the original text — and no redact has gone out yet.
    expect(b.redacted, isEmpty);
    expect(c.events.single.redacted, isTrue);
    expect(c.events.single.id, bubble.id);
    expect(c.events.where((e) => !e.redacted && e.body == 'slow'), isEmpty);

    b.gate.complete(r'$real10');
    await sending;
    expect(await deleting, isTrue);
    expect(b.redacted, [r'$real10']);
    expect(c.events.single.id, r'$real10');
    expect(c.events.single.redacted, isTrue);
    expect((c.events.single.body ?? ''), isEmpty);
  });

  test('delete of a temp- bubble whose send fails just removes it', () async {
    final b = _Backend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    final sending = c.sendText('nope');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final deleting = c.deleteMessage(c.events.single);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    b.gate.completeError(Exception('offline'));
    await sending;
    await deleting;
    expect(b.redacted, isEmpty);
    expect(c.events.where((e) => e.body == 'nope'), isEmpty);
  });

  // T3, changed: it used to expect false and a kept echo, because the backend
  // had no abort. The core can now abort a queued request, so the delete takes
  // it out of the queue (no redact: there is no server event) and succeeds.
  test('delete of a queued- echo with no twin aborts it in the core, sends no '
      'redact and removes the echo', () async {
    final b = _Backend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    final echo = BCEvent(
      'queued-txn1',
      senderId: _me,
      body: 'later',
      messageType: 'm.text',
      originServerTs: 1700000000000,
      status: BCEventStatus.queued,
    );
    c.events = [echo];
    b.pending = [
      {'transaction_id': 'txn1', 'body': 'later', 'msgtype': 'm.text'},
    ];
    expect(await c.deleteMessage(echo), isTrue);
    expect(b.redacted, isEmpty);
    expect(b.aborts, ['txn1']);
    expect(c.events, isEmpty);
  });
}
