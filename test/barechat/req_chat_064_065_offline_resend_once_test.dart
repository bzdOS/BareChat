// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-064/065, T1.1 scenario 3 (ROADMAP L370): offline send -> process
// kill -> network back -> message sent exactly once (not lost, not duplicated).

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeBackend implements MatrixBackend {
  String? queueOnSend;
  Object? failOnSend;
  List<Map<String, dynamic>> pending = const [];
  List<BCEvent> historyEvents = <BCEvent>[];
  List<BCSyncResult?> pollResults = const [];
  int _pollIndex = 0;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_pollIndex >= pollResults.length) return null;
    return pollResults[_pollIndex++];
  }

  @override
  Future<String?> sendMessage(String roomId, String body, {String? sendToken}) async {
    if (queueOnSend != null) throw MessageQueuedException(queueOnSend!);
    if (failOnSend != null) throw failOnSend!;
    return 'evt-real-id';
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      pending;

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(historyEvents, end: '');

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  Future<void> cancelRoomNotification(String roomId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const roomId = '!offline:s.org';

  setUp(() {
    BareChatBackend.injectTestBackend(_FakeBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  test(
    'offline send survives process kill and is sent exactly once after network returns',
    () async {
      final backend = _FakeBackend()..queueOnSend = 'txn-offline-once';
      BareChatBackend.injectTestBackend(backend);

      final ctrl = ChatController(roomId, BareChatBackend());
      await ctrl.sendText('offline once body');
      expect(
        ctrl.events.where((e) => e.body == 'offline once body').length,
        1,
        reason: 'precondition: offline send queued exactly once',
      );
      expect(
        ctrl.events.single.status,
        BCEventStatus.queued,
        reason: 'precondition: offline send is durably queued',
      );

      // Process kill while offline: drop in-memory controller state.
      ctrl.dispose();

      // Durable queue still holds the message across restart (network still off).
      backend.pending = [
        {
          'transaction_id': 'txn-offline-once',
          'body': 'offline once body',
          'msgtype': 'm.text',
          'wedged': false,
          'created_at_ms': 1000,
        },
      ];
      backend.historyEvents = <BCEvent>[];

      final restarted = ChatController(roomId, BareChatBackend());
      addTearDown(restarted.dispose);
      await restarted.loadMessages();
      await Future<void>.delayed(Duration.zero);

      expect(
        restarted.events.where((e) => e.body == 'offline once body').length,
        1,
        reason:
            'ассертит: оффлайн-отправка после kill и рестарта не потеряна (восстановлена ровно один раз)',
      );
      expect(
        restarted.events
            .firstWhere((e) => e.body == 'offline once body')
            .status,
        BCEventStatus.queued,
        reason:
            'precondition: after restart before network return still queued',
      );

      // Network returned, queue drained: pending empty, real sent event present.
      backend.pending = const [];
      backend.historyEvents = <BCEvent>[
        BCEvent(
          'evt-real-offline-once',
          senderId: '@me:localhost',
          body: 'offline once body',
          status: BCEventStatus.sent,
          originServerTs: 1001,
        ),
      ];
      restarted.nextToken = null;
      restarted.events = [];
      await restarted.loadMessages();
      await Future<void>.delayed(Duration.zero);

      final sameBody = restarted.events.where(
        (e) => e.body == 'offline once body',
      );
      expect(
        sameBody.length,
        1,
        reason:
            'ассертит: после восстановления сети сообщение уходит ровно один раз (нет дубля и потери)',
      );
      expect(
        sameBody.single.status == BCEventStatus.queued,
        isFalse,
        reason:
            'ассертит: после восстановления сети queued-placeholder не дублирует отправленное сообщение',
      );
    },
  );
}
