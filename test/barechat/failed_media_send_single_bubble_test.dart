// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_FAILED_MEDIA_SEND_SINGLE_BUBBLE_TEST
// purpose: One attachment whose upload the server refuses (413 M_TOO_LARGE)
//   is one bubble, the failed one with retry, not that bubble plus a second
//   "waiting to send" copy.
// intent: The core leaves the refused request in the SDK send queue and
//   reports the failure with its txn; the bubble becomes `queued-<txn>` so the
//   next reconcile finds the same bubble instead of adding a second one (the
//   old body-matching guess in Dart is gone).
// END_FAILED_MEDIA_SEND_SINGLE_BUBBLE_TEST
import 'dart:async';
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = '!dup:localhost';

class _Backend implements MatrixBackend {
  List<BCSyncResult?> pollResults = const [];
  List<Map<String, dynamic>> pending = const [];
  int polled = 0;
  Completer<void>? gate;

  @override
  String? get userId => '@me:localhost';
  @override
  Future<int> mediaUploadLimit() async => -1;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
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
  }) async {
    await gate!.future;
    // The core holds the refused request in its queue and says so: the
    // failure carries the queue's transaction id.
    throw const MessageFailedException('txn-big', '413 M_TOO_LARGE');
  }
  @override
  Future<BCSyncResult?> syncPoll() async {
    if (polled >= pollResults.length) return null;
    return pollResults[polled++];
  }

  @override
  Future<BCMessagesResult> getMessages(String roomId,
          {String? from, int limit = 30}) async =>
      BCMessagesResult(<BCEvent>[], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [];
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
  String? getAccessTokenSync() => null;
  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      pending;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Backend backend;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() {
    backend = _Backend()..gate = Completer<void>();
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(() {
    BareChatBackend().stopSync();
    BareChatBackend.resetBackend();
  });

  Future<void> tick() async {
    final target = backend.polled + 1;
    backend.pollResults = [
      for (var i = 0; i < target; i++)
        BCSyncResult('b$i', rooms: [
          BCRoom.fromJson({'id': _id, 'name': 'R', 'membership': 'join'}),
        ]),
    ];
    await BareChatBackend().startSync();
    for (var i = 0; i < 60 && backend.polled < target; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(backend.polled, target, reason: 'the sync tick was delivered');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    BareChatBackend().stopSync();
  }

  final entry = {
    'transaction_id': 'txn-big',
    'body': 'big.bin',
    'msgtype': 'm.file',
    'wedged': true,
    'created_at_ms': 1000,
  };

  // covers: REQ-CHAT-049
  test('refused upload, queue still lists it, tick after the failure: '
      'one failed bubble', () async {
    final ctrl = ChatController(_id, BareChatBackend());

    final sending = ctrl
        .sendMedia(Uint8List(8), 'application/octet-stream', 'big.bin', 'm.file')
        .then<Object?>((v) => v, onError: (Object e) => e);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    backend.pending = [entry];
    backend.gate!.complete();
    await sending;
    await tick();
    final mine = ctrl.events.where((e) => e.body == 'big.bin').toList();
    expect(mine, hasLength(1), reason: 'one file, one bubble');
    expect(mine.single.status, BCEventStatus.error);
    expect(mine.single.id, 'queued-txn-big',
        reason: 'the failed bubble is the core\'s queue entry, by its txn');
    ctrl.dispose();
  });

  // covers: REQ-CHAT-049
  test('tick while the upload is still running, then it fails: still '
      'one failed bubble', () async {
    final ctrl = ChatController(_id, BareChatBackend());

    final sending = ctrl
        .sendMedia(Uint8List(8), 'application/octet-stream', 'big.bin', 'm.file')
        .then<Object?>((v) => v, onError: (Object e) => e);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    backend.pending = [entry];
    await tick();
    expect(ctrl.events.where((e) => e.body == 'big.bin'), hasLength(1));
    backend.gate!.complete();
    await sending;
    await tick();
    final mine = ctrl.events.where((e) => e.body == 'big.bin').toList();
    expect(mine, hasLength(1), reason: 'one file, one bubble');
    expect(mine.single.status, BCEventStatus.error);
    ctrl.dispose();
  });

  // covers: REQ-CHAT-049
  test('a different queued file with another name is still shown '
      'next to the failed one', () async {
    final ctrl = ChatController(_id, BareChatBackend());

    final sending = ctrl
        .sendMedia(Uint8List(8), 'application/octet-stream', 'big.bin', 'm.file')
        .then<Object?>((v) => v, onError: (Object e) => e);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    backend.gate!.complete();
    await sending;
    backend.pending = [
      entry,
      {...entry, 'transaction_id': 'txn-other', 'body': 'other.bin'},
    ];
    await tick();
    expect(ctrl.events.where((e) => e.body == 'big.bin'), hasLength(1));
    expect(ctrl.events.where((e) => e.body == 'other.bin'), hasLength(1));
    ctrl.dispose();
  });
}
