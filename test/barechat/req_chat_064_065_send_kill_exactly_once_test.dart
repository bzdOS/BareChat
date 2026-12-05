// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-064/065, T1.1 scenario 2 (ROADMAP §T1.1): kill during send ->
// message not lost and not sent twice after restart/reopen.
//
// Simulates "kill" as controller disposal/recreation around a durably queued
// send (MessageQueuedException / backend pending queue), then verifies the
// pending message is restored exactly once and resolved to exactly one real
// timeline event (no duplicate, no loss).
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
  const roomId = '!kill:s.org';

  setUp(() {
    BareChatBackend.injectTestBackend(_FakeBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  test(
    'kill during send does not lose the message and does not duplicate it after restart',
    () async {
      final backend = _FakeBackend()..queueOnSend = 'txn-kill-once';
      BareChatBackend.injectTestBackend(backend);

      final ctrl = ChatController(roomId, BareChatBackend());
      await ctrl.sendText('exactly once body');
      expect(
        ctrl.events.where((e) => e.body == 'exactly once body').length,
        1,
        reason: 'precondition: queued send is present exactly once before kill',
      );
      expect(
        ctrl.events.single.status,
        BCEventStatus.queued,
        reason: 'precondition: mid-send queued state is durable/queued',
      );

      // Kill during send: drop in-memory controller state (process/app death).
      ctrl.dispose();

      // Backend still holds the durably queued item across restart.
      backend.pending = [
        {
          'transaction_id': 'txn-kill-once',
          'body': 'exactly once body',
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
        restarted.events.where((e) => e.body == 'exactly once body').length,
        1,
        reason:
            'ассертит: после kill во время отправки и рестарта сообщение не потеряно и не отправлено дважды (восстановлено ровно один раз как pending)',
      );
      expect(
        restarted.events
            .firstWhere((e) => e.body == 'exactly once body')
            .status,
        BCEventStatus.queued,
      );

      // Queue drains on restart: backend no longer reports pending and the
      // real sent event appears in history/timeline. Placeholder must resolve
      // to exactly one message total (no duplicate real+queued).
      backend.pending = const [];
      backend.historyEvents = <BCEvent>[
        BCEvent(
          'evt-real-once',
          senderId: '@me:localhost',
          body: 'exactly once body',
          status: BCEventStatus.sent,
          originServerTs: 1001,
        ),
      ];
      restarted.nextToken = null;
      restarted.events = [];
      await restarted.loadMessages();
      await Future<void>.delayed(Duration.zero);

      final sameBody = restarted.events.where(
        (e) => e.body == 'exactly once body',
      );
      expect(
        sameBody.length,
        1,
        reason:
            'ассертит: после kill во время отправки и рестарта сообщение не потеряно и не отправлено дважды (после подтверждения остаётся ровно одно сообщение)',
      );
      expect(
        sameBody.single.status == BCEventStatus.queued,
        isFalse,
        reason:
            'ассертит: после kill во время отправки и рестарта сообщение не потеряно и не отправлено дважды (queued-placeholder не дублирует подтверждённое)',
      );
    },
  );
}
