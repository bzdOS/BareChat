// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-064/065 (requirements/audit/chat_timeline.xml): regression tests
// for the silent-message-loss defects a live audit found against the real
// mrgd homeserver (2026-08-27) — see native/barechat_core/src/lib.rs's
// `chat_064_065_repro` test module for the live, real-server proof of the
// root cause and the fix (matrix-sdk's SendQueue was never used at all;
// `barechat_send_message` called a direct, unqueued, unpersisted
// `Room::send_raw`).
//
// This file covers the DART-SIDE half of the fix with a fake backend (no
// live homeserver needed, since the Dart layer's job here is purely
// reacting to what the backend already reports — see MessageQueuedException
// and MatrixBackend.getPendingSends's own doc comments):
//
// 1. A message the backend could only durably queue (offline, or a
//    recoverable error) must render as `BCEventStatus.queued`, never
//    `error` — "not sent yet" is a different fact from "given up", and
//    conflating them is exactly how this bug lost messages silently.
// 2. Reopening a room (loadMessages()) must restore a still-pending
//    message from MatrixBackend.getPendingSends — before this fix, nothing
//    the backend didn't return synchronously from THIS call had any way to
//    survive the room being reloaded from server history alone.
// 3. Once the backend no longer reports a message pending (sent for real,
//    or aborted), the placeholder bubble must be removed on the next
//    reconciliation instead of lingering forever.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

/// A scriptable fake covering only what these tests touch; `noSuchMethod`
/// covers every other abstract `MatrixBackend` member (same pattern as
/// req_e2ee_020_chat_list_encryption_claim_test.dart's `_FakeBackend`).
class _FakeBackend implements MatrixBackend {
  /// If set, `sendMessage` throws `MessageQueuedException(this)` instead of
  /// returning an event id.
  String? queueOnSend;

  /// If set (and [queueOnSend] is null), `sendMessage` throws this instead.
  Object? failOnSend;
  List<Map<String, dynamic>> pending = const [];
  List<BCEvent> historyEvents = <BCEvent>[];

  /// Scripted syncPoll() results, consumed one per call (same pattern as
  /// req_e2ee_020_chat_list_encryption_claim_test.dart's `_FakeBackend`).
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const roomId = '!pending:s.org';

  setUp(() {
    BareChatBackend.injectTestBackend(_FakeBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  group(
    'REQ-CHAT-064/065: sendText renders a durably-queued send distinctly from a real failure',
    () {
      test('MessageQueuedException marks the bubble queued, not error', () async {
        final backend = _FakeBackend()..queueOnSend = 'txn-abc';
        BareChatBackend.injectTestBackend(backend);

        final ctrl = ChatController(roomId, BareChatBackend());
        addTearDown(ctrl.dispose);

        await ctrl.sendText('hello while offline');

        expect(ctrl.events, hasLength(1));
        expect(
          ctrl.events.single.status,
          BCEventStatus.queued,
          reason:
              'REQ-CHAT-064/065: a durably-queued-but-unconfirmed send must not be '
              'shown as BCEventStatus.error — that would say "given up", which is not '
              'true, and is exactly the fact this fix stops conflating.',
        );
        expect(ctrl.events.single.body, 'hello while offline');
      });

      test(
        'a genuine (non-queued) failure still marks the bubble error, unchanged behavior',
        () async {
          final backend = _FakeBackend()
            ..failOnSend = Exception('kicked from room');
          BareChatBackend.injectTestBackend(backend);

          final ctrl = ChatController(roomId, BareChatBackend());
          addTearDown(ctrl.dispose);

          await ctrl.sendText('this really failed');

          expect(ctrl.events, hasLength(1));
          expect(
            ctrl.events.single.status,
            BCEventStatus.error,
            reason:
                'a genuine, non-recoverable failure (anything other than '
                'MessageQueuedException) must keep behaving exactly as before this fix',
          );
        },
      );
    },
  );

  group('REQ-CHAT-064/065: reopening a room restores a still-pending message', () {
    test(
      'loadMessages() re-renders a message the backend still has durably queued',
      () async {
        final backend = _FakeBackend()
          ..historyEvents =
              <BCEvent>[] // server history alone has nothing
          ..pending = [
            {
              'transaction_id': 'txn-1',
              'body': 'still trying to send this',
              'msgtype': 'm.text',
              'wedged': false,
              'created_at_ms': 1000,
            },
          ];
        BareChatBackend.injectTestBackend(backend);

        final ctrl = ChatController(roomId, BareChatBackend());
        addTearDown(ctrl.dispose);

        await ctrl.loadMessages();
        // getPendingSends() is awaited via an unawaited Future inside
        // loadMessages(); give it one microtask turn to actually resolve
        // (a fake backend's Future.value resolves on the next microtask, not
        // synchronously).
        await Future<void>.delayed(Duration.zero);

        expect(
          ctrl.events.any(
            (e) =>
                e.body == 'still trying to send this' &&
                e.status == BCEventStatus.queued,
          ),
          isTrue,
          reason:
              'REQ-CHAT-064/065: before this fix, the ONLY place a pending/failed '
              'send existed was this in-memory events list — reloading it from server '
              'history (as loadMessages() just did above) silently dropped it, even '
              'though the message itself was never actually lost.',
        );
      },
    );

    test(
      'a wedged (non-recoverable) queued item renders as error, not queued — it will NOT auto-retry',
      () async {
        final backend = _FakeBackend()
          ..historyEvents = <BCEvent>[]
          ..pending = [
            {
              'transaction_id': 'txn-2',
              'body': 'this one gave up for real',
              'msgtype': 'm.text',
              'wedged': true,
              'created_at_ms': 2000,
            },
          ];
        BareChatBackend.injectTestBackend(backend);

        final ctrl = ChatController(roomId, BareChatBackend());
        addTearDown(ctrl.dispose);

        await ctrl.loadMessages();
        await Future<void>.delayed(Duration.zero);

        final restored = ctrl.events.firstWhere(
          (e) => e.body == 'this one gave up for real',
        );
        expect(
          restored.status,
          BCEventStatus.error,
          reason:
              'a wedged (non-recoverable) request will NOT be retried by the '
              'backend — that is the one queued case that genuinely IS "given up", '
              'so it must render (and offer retry) like any other failed send',
        );
      },
    );

    testWidgets(
      'a bubble the backend no longer reports pending is removed by the next sync-tick reconciliation',
      (tester) async {
        final backend = _FakeBackend()
          ..historyEvents = <BCEvent>[]
          ..pending = [
            {
              'transaction_id': 'txn-3',
              'body': 'will resolve soon',
              'msgtype': 'm.text',
              'wedged': false,
              'created_at_ms': 3000,
            },
          ]
          // One real sync tick, delivering nothing new for this room — proves
          // the removal happens via ChatController's own onSync reconciliation
          // (chat_controller.dart), NOT via loadMessages() wiping `events`
          // wholesale (which would trivially "pass" this assertion for the
          // wrong reason).
          ..pollResults = [
            BCSyncResult('batch1', rooms: [BCRoom(roomId)]),
          ];
        BareChatBackend.injectTestBackend(backend);

        final ctrl = ChatController(roomId, BareChatBackend());

        await tester.runAsync(ctrl.loadMessages);
        await tester.pump();
        expect(
          ctrl.events.any((e) => e.body == 'will resolve soon'),
          isTrue,
          reason: 'precondition: the pending bubble is restored on room open',
        );

        // The backend no longer has anything pending (it was actually sent,
        // or aborted). Drive one real sync tick through the live `onSync`
        // stream, exactly what happens continuously while the room stays
        // open — no loadMessages()/reopen involved.
        backend.pending = const [];
        await BareChatBackend().startSync();
        addTearDown(() => BareChatBackend().stopSync());
        await tester.pump(const Duration(milliseconds: 1300));

        expect(
          ctrl.events.any((e) => e.body == 'will resolve soon'),
          isFalse,
          reason:
              'a queued placeholder must not linger once the backend no longer '
              'reports it pending — the real event (if it was actually sent) arrives '
              'separately via the normal timeline merge',
        );
        BareChatBackend().stopSync();
        ctrl.dispose();
      },
    );
  });
}
