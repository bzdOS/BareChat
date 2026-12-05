// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A send the SDK could only queue (network cut) shows one bubble. The send
// queue reports the same request on the next sync tick; the optimistic bubble
// and that entry must be one item, matched by the transaction id.
import 'dart:async';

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
  Completer<String?>? sendGate;

  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<String?> sendMessage(String roomId, String body, {String? sendToken}) async =>
      sendGate != null
          ? sendGate!.future
          : throw const MessageQueuedException('txn-dup');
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
    backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(() {
    BareChatBackend().stopSync();
    BareChatBackend.resetBackend();
  });

  testWidgets('queued send plus a sync tick that lists it as pending: one bubble',
      (tester) async {
    final ctrl = ChatController(_id, BareChatBackend());
    await ctrl.sendText('after restore');
    expect(ctrl.events.where((e) => e.body == 'after restore'), hasLength(1));

    backend.pending = [
      {
        'transaction_id': 'txn-dup',
        'body': 'after restore',
        'msgtype': 'm.text',
        'wedged': false,
        'created_at_ms': 1000,
      },
    ];
    backend.pollResults = [
      BCSyncResult('b', rooms: [
        BCRoom.fromJson({'id': _id, 'name': 'R', 'membership': 'join'}),
      ]),
    ];
    await BareChatBackend().startSync();
    for (var i = 0; i < 50 && backend.polled < 1; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(backend.polled, 1);
    await tester.pump(const Duration(milliseconds: 200));

    expect(
      ctrl.events.where((e) => e.body == 'after restore'),
      hasLength(1),
      reason: 'optimistic bubble and the send-queue entry are one request',
    );
    BareChatBackend().stopSync();
    ctrl.dispose();
  });

  // The SDK queue already holds the request while the send call is still
  // waiting for its result; a tick in that window used to add a second
  // (clock) bubble next to the optimistic one, and the finished send left
  // the first one as sent.
  testWidgets('tick while the send is in flight and already queued: one bubble',
      (tester) async {
    backend.sendGate = Completer<String?>();
    final ctrl = ChatController(_id, BareChatBackend());
    final sending = ctrl.sendText('after restore');
    await tester.pump(const Duration(milliseconds: 50));

    backend.pending = [
      {
        'transaction_id': 'txn-dup',
        'body': 'after restore',
        'msgtype': 'm.text',
        'wedged': false,
        'created_at_ms': 1000,
      },
    ];
    backend.pollResults = [
      BCSyncResult('b', rooms: [
        BCRoom.fromJson({'id': _id, 'name': 'R', 'membership': 'join'}),
      ]),
    ];
    await BareChatBackend().startSync();
    for (var i = 0; i < 50 && backend.polled < 1; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      ctrl.events.where((e) => e.body == 'after restore'),
      hasLength(1),
      reason: 'in-flight optimistic bubble and the queue entry are one send',
    );

    backend.pending = const [];
    backend.sendGate!.complete('\$real:localhost');
    await sending;
    expect(ctrl.events.where((e) => e.body == 'after restore'), hasLength(1));
    expect(ctrl.events.single.status, BCEventStatus.sent);
    BareChatBackend().stopSync();
    ctrl.dispose();
  });
}
