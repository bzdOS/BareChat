// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_FAILED_SEND_KEEP_TEST
// purpose: A send that failed for good is HELD BY THE CORE, not by the app:
//   the error bubble carries the core's txn, Retry is the core's retry of that
//   txn (never a second sendMessage), Discard is the core's abort, and the
//   failed message survives reopening the room because the core lists it.
// intent: Before, the app kept its own copy of the failed text (FailedSendStore),
//   decided itself whether it could be resent and resent a second copy next to
//   the one the core still held.
// END_FAILED_SEND_KEEP_TEST
import 'dart:async';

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
  int sends = 0;
  final retries = <String>[];
  final aborts = <String>[];

  /// What the core lists as pending; the test fills it like the core would.
  List<Map<String, dynamic>> pending = [];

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

  int mediaSends = 0;

  /// Called for every media send; throw to fail.
  Future<Map<String, dynamic>?> Function() onMedia =
      () async => {'event_id': 'evt-media'};

  @override
  Future<Map<String, dynamic>?> sendMedia(
    String roomId,
    List<int> data,
    String mimeType,
    String filename, {
    String? caption,
    String? replyEventId,
    int? width,
    int? height,
    int? durationMs,
    bool isVoice = false,
    bool videoNote = false,
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
    String? sendToken,
  }) {
    mediaSends++;
    return onMedia();
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      pending;
  @override
  Future<String> retryPendingSend(String roomId, String txnId) async {
    retries.add(txnId);
    pending = [];
    return 'retried';
  }

  @override
  Future<String> abortPendingSend(String roomId, String txnId) async {
    aborts.add(txnId);
    pending = [];
    return 'aborted';
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(<BCEvent>[], end: '');
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _zero =
    'zero_recipient_devices: this message could not be shared with any other '
    "member's device in this room";

Map<String, dynamic> _heldEntry(String txn, String body, {bool canRetry = true}) => {
  'transaction_id': txn,
  'body': body,
  'msgtype': 'm.text',
  'wedged': true,
  'created_at_ms': 1700000000000,
  'kind': 'text',
  'wedge_reason': 'failed_before_queue',
  'can_retry': canRetry,
};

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

  test('a failed send shows an error bubble that carries the core txn and '
      "the core's can_retry", () async {
    backend.pending = [_heldEntry('txn1', 'do not lose me')];
    backend.onSend = () async => throw const MessageFailedException('txn1', _zero);
    final c = open();
    await c.sendText('do not lose me');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.events, hasLength(1));
    expect(c.events.single.id, 'queued-txn1');
    expect(c.events.single.status, BCEventStatus.error);
    expect(c.events.single.canRetry, isTrue);
  });

  test('can_retry false from the core: the bubble is not retryable', () async {
    backend.pending = [_heldEntry('txn1', 'nope', canRetry: false)];
    backend.onSend = () async => throw const MessageFailedException('txn1', _zero);
    final c = open();
    await c.sendText('nope');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.events.single.status, BCEventStatus.error);
    expect(c.events.single.canRetry, isFalse);
  });

  test('reopening the room restores the failed message from the core',
      () async {
    backend.pending = [_heldEntry('txn1', 'do not lose me')];
    backend.onSend = () async => throw const MessageFailedException('txn1', _zero);
    await open().sendText('do not lose me');

    final reopened = open();
    await reopened.loadMessages();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(reopened.events, hasLength(1));
    expect(reopened.events.single.id, 'queued-txn1');
    expect(reopened.events.single.body, 'do not lose me');
    expect(reopened.events.single.status, BCEventStatus.error);
    expect(reopened.events.single.canRetry, isTrue);
  });

  test('Retry is the core retry of that txn: one sendMessage in total, never '
      'a second copy', () async {
    backend.pending = [_heldEntry('txn1', 'retry me')];
    backend.onSend = () async => throw const MessageFailedException('txn1', _zero);
    final c = open();
    await c.sendText('retry me');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(backend.sends, 1);
    final ok = await c.retryPending('txn1');
    expect(ok, isTrue);
    expect(backend.retries, ['txn1']);
    expect(backend.sends, 1, reason: 'a retry must not send a second copy');
    expect(c.events.single.status, BCEventStatus.queued);
  });

  test('Discard is the core abort of that txn and removes the bubble',
      () async {
    backend.pending = [_heldEntry('txn1', 'drop me')];
    backend.onSend = () async => throw const MessageFailedException('txn1', _zero);
    final c = open();
    await c.sendText('drop me');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await c.discardFailedSend(c.events.single);
    expect(backend.aborts, ['txn1']);
    expect(c.events, isEmpty);
    final again = open();
    await again.loadMessages();
    expect(again.events, isEmpty);
  });

  test('a failure the core does not hold: error bubble with no txn, nothing '
      'to retry, Discard is local only', () async {
    backend.onSend = () async => throw Exception('room not found');
    final c = open();
    await c.sendText('unheld');
    expect(c.events.single.status, BCEventStatus.error);
    expect(c.events.single.id, startsWith('temp-'));
    expect(c.events.single.canRetry, isFalse);
    await c.discardFailedSend(c.events.single);
    expect(backend.aborts, isEmpty);
    expect(c.events, isEmpty);
  });

  test('a send that returns no event id is an error, not endless sending',
      () async {
    backend.onSend = () async => null;
    final c = open();
    await c.sendText('no id');
    expect(c.events.single.status, BCEventStatus.error);
  });

  test('a failure after the timeline was reloaded mid-send still shows',
      () async {
    final gate = Completer<String?>();
    backend.onSend = () => gate.future;
    final c = open();
    final sending = c.sendText('in flight');
    await Future<void>.delayed(Duration.zero);
    await c.loadMessages();
    // Prod (lib/barechat/ui/chat_controller.dart:1505-1524,1511-1521):
    // initial load preserves in-flight sending bubbles via
    // _preserveInFlightSending so a reload does not hide an active send.
    expect(c.events, hasLength(1));
    expect(c.events.single.status, BCEventStatus.sending);
    backend.pending = [_heldEntry('txn1', 'in flight')];
    gate.completeError(const MessageFailedException('txn1', _zero));
    await sending;
    expect(c.events, hasLength(1));
    expect(c.events.single.status, BCEventStatus.error);
    expect(c.events.single.body, 'in flight');
  });

  test('a queued send is shown queued, not failed', () async {
    backend.onSend = () async => throw const MessageQueuedException('t1');
    final c = open();
    await c.sendText('queued');
    expect(c.events.single.status, BCEventStatus.queued);
  });
  Map<String, dynamic> heldMedia(String txn) => {
    'transaction_id': txn,
    'body': 'a.png',
    'msgtype': 'm.image',
    'wedged': true,
    'created_at_ms': 1700000000000,
    'kind': 'media',
    'wedge_reason': 'failed_before_queue',
    'can_retry': true,
  };

  test('a media send that failed before the queue: bubble queued-<txn>, '
      'Retry is the core retry of that txn, never a second media send',
      () async {
    backend.pending = [heldMedia('mtxn1')];
    backend.onMedia = () async => throw const MessageFailedException('mtxn1', _zero);
    final c = open();
    await c.sendMedia([1, 2, 3], 'image/png', 'a.png', 'm.image');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(backend.mediaSends, 1);
    expect(c.events, hasLength(1));
    expect(c.events.single.id, 'queued-mtxn1');
    expect(c.events.single.status, BCEventStatus.error);
    expect(c.events.single.canRetry, isTrue);
    final ok = await c.retryPending('mtxn1');
    expect(ok, isTrue);
    expect(backend.retries, ['mtxn1']);
    expect(backend.mediaSends, 1, reason: 'a retry must not send the media again from Dart');
  });

  test('Discard of a held media send is the core abort of that txn',
      () async {
    backend.pending = [heldMedia('mtxn2')];
    backend.onMedia = () async => throw const MessageFailedException('mtxn2', _zero);
    final c = open();
    await c.sendMedia([1, 2, 3], 'image/png', 'a.png', 'm.image');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await c.discardFailedSend(c.events.single);
    expect(backend.aborts, ['mtxn2']);
    expect(c.events, isEmpty);
  });
}
