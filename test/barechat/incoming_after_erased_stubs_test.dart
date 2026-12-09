// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!last:localhost';

BCEvent _msg(String id, String body, int ts, {String from = '@b:localhost'}) =>
    BCEvent(id,
        senderId: from, body: body, messageType: 'm.text',
        eventType: 'm.room.message', originServerTs: ts,
        content: {'body': body, 'msgtype': 'm.text'});

BCEvent _hello() => _msg(r'$hello', 'hello', 1000);
BCEvent _d1() => _msg(r'$d1', 'erased-by-a', 2000, from: '@a:localhost');
BCEvent _d2() => _msg(r'$d2', 'erased-by-b', 3000);
BCEvent _stub(String id, String from, int ts) => BCEvent(id,
    senderId: from, eventType: 'm.room.message', redacted: true,
    originServerTs: ts, content: {});

Map<String, dynamic> _redaction(String id, String target, String from, int ts) => {
      'id': id, 'sender_id': from, 'event_type': 'm.room.redaction',
      'content': {'redacts': target, 'reason': 'del'}, 'origin_server_ts': ts,
    };

Map<String, dynamic> _lastJson() => {
      'id': r'$last', 'sender_id': '@b:localhost', 'event_type': 'm.room.message',
      'content': {'body': 'last', 'msgtype': 'm.text'}, 'origin_server_ts': 9000,
    };

class _Backend implements MatrixBackend {
  /// Every getMessages(from == null) call, in order; completed by the test.
  final firstPages = <Completer<BCMessagesResult>>[];
  final older = Completer<BCMessagesResult>();
  /// A queue of sync ticks, handed out one per syncPoll.
  final polls = <BCSyncResult?>[];
  @override
  String? get userId => '@a:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => polls.isEmpty ? null : polls.removeAt(0);
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCMessagesResult> getMessages(String roomId,
      {String? from, int limit = 30}) {
    if (from != null) return older.future;
    final c = Completer<BCMessagesResult>();
    firstPages.add(c);
    return c.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _tick(List<Map<String, dynamic>> evs) => BCSyncResult('b', rooms: [
      BCRoom.fromJson({'id': _roomId, 'new_events': evs, 'limited': false}),
    ]);

/// Runs the sync loop until the queued ticks are consumed.
Future<void> _drain(WidgetTester tester) async {
  await BareChatBackend().startSync();
  await tester.pump(const Duration(seconds: 10));
  BareChatBackend().stopSync();
}

void _expectLastNewest(ChatController c, String why) {
  expect(c.events.map((e) => e.id), contains(r'$last'), reason: '$why: events');
  expect(c.events.first.id, r'$last', reason: '$why: newest event');
  expect(c.filteredEvents.first.id, r'$last', reason: '$why: newest shown');
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  Future<(_Backend, ChatController)> open(WidgetTester tester) async {
    await AppState().setBool(SettingKeys.allowErase, true);
    final b = _Backend();
    BareChatBackend.injectTestBackend(b);
    final ctrl = ChatController(_roomId, BareChatBackend());
    return (b, ctrl);
  }

  Future<void> finish(ChatController c) async {
    c.dispose();
    await AppState().setBool(SettingKeys.allowErase, false);
  }

  final redA = _redaction(r'$Ra', r'$d1', '@a:localhost', 4000);
  final redB = _redaction(r'$Rb', r'$d2', '@b:localhost', 5000);

  testWidgets('1: chat open, two messages erased while open, then "last" arrives',
      (tester) async {
    final (b, ctrl) = await open(tester);
    final load = ctrl.loadMessages();
    b.firstPages.single.complete(BCMessagesResult([_d2(), _d1(), _hello()], end: ''));
    await tester.runAsync(() => load);
    b.polls.addAll([_tick([redA]), _tick([redB]), _tick([_lastJson()])]);
    await _drain(tester);
    expect(b.polls, isEmpty, reason: 'all ticks consumed');
    expect(ctrl.events.where((e) => e.redacted).length, 2);
    _expectLastNewest(ctrl, 'after both redactions');
    await finish(ctrl);
  });

  testWidgets('1b: redactions and "last" in one tick', (tester) async {
    final (b, ctrl) = await open(tester);
    final load = ctrl.loadMessages();
    b.firstPages.single.complete(BCMessagesResult([_d2(), _d1(), _hello()], end: ''));
    await tester.runAsync(() => load);
    b.polls.add(_tick([redA, redB, _lastJson()]));
    await _drain(tester);
    expect(ctrl.events.where((e) => e.redacted).length, 2);
    _expectLastNewest(ctrl, 'single tick');
    await finish(ctrl);
  });

  // Where the in-flight first page resolves relative to the three ticks.
  for (final resolveAfter in [0, 1, 2, 3]) {
    for (final pageKind in ['original', 'redacted', 'hello-only']) {
      testWidgets(
          '2: first page in flight, resolves after $resolveAfter of 3 ticks, page=$pageKind',
          (tester) async {
        final (b, ctrl) = await open(tester);
        final ticks = [_tick([redA]), _tick([redB]), _tick([_lastJson()])];
        final load = ctrl.loadMessages();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        // Deliver ticks one at a time, resolving the page in between.
        Future<void> deliver(int i) async {
          b.polls.add(ticks[i]);
          await _drain(tester);
          expect(b.polls, isEmpty);
        }

        for (var i = 0; i < resolveAfter; i++) {
          await deliver(i);
        }
        final page = switch (pageKind) {
          'original' => [_d2(), _d1(), _hello()],
          'redacted' => [_stub(r'$d2', '@b:localhost', 3000), _stub(r'$d1', '@a:localhost', 2000), _hello()],
          _ => [_hello()],
        };
        b.firstPages.single.complete(BCMessagesResult(page, end: ''));
        await tester.runAsync(() => load);
        for (var i = resolveAfter; i < 3; i++) {
          await deliver(i);
        }
        // A page without the two messages cannot turn their redactions into stubs.
        if (pageKind != 'hello-only') {
          expect(ctrl.events.where((e) => e.redacted).length, 2, reason: 'both stubs');
        }
        _expectLastNewest(ctrl, 'resolve after $resolveAfter / $pageKind');
        await finish(ctrl);
      });
    }
  }

  testWidgets('3: chat reopened (new controller) with hello + two stubs, then "last"',
      (tester) async {
    final (b, first) = await open(tester);
    final l1 = first.loadMessages();
    b.firstPages[0].complete(BCMessagesResult([_d2(), _d1(), _hello()], end: ''));
    await tester.runAsync(() => l1);
    first.dispose();

    final ctrl = ChatController(_roomId, BareChatBackend());
    final l2 = ctrl.loadMessages();
    b.firstPages[1].complete(BCMessagesResult([
      _stub(r'$d2', '@b:localhost', 3000),
      _stub(r'$d1', '@a:localhost', 2000),
      _hello(),
    ], end: ''));
    await tester.runAsync(() => l2);
    expect(ctrl.events.length, 3);
    b.polls.add(_tick([_lastJson()]));
    await _drain(tester);
    _expectLastNewest(ctrl, 'reopened');
    await finish(ctrl);
  });

  testWidgets('3b: reopened, "last" arrives while the reopen load is still in flight',
      (tester) async {
    final (b, ctrl) = await open(tester);
    final l = ctrl.loadMessages();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    b.polls.add(_tick([_lastJson()]));
    await _drain(tester);
    b.firstPages.single.complete(BCMessagesResult([
      _stub(r'$d2', '@b:localhost', 3000),
      _stub(r'$d1', '@a:localhost', 2000),
      _hello(),
    ], end: ''));
    await tester.runAsync(() => l);
    _expectLastNewest(ctrl, 'page landed after last');
    await finish(ctrl);
  });

  testWidgets('4a: an older page landing after "last" does not drop it', (tester) async {
    final (b, ctrl) = await open(tester);
    final l = ctrl.loadMessages();
    b.firstPages.single.complete(BCMessagesResult([_d2(), _d1(), _hello()], end: 'p1'));
    await tester.runAsync(() => l);
    final more = ctrl.loadMore();
    b.polls.addAll([_tick([redA, redB]), _tick([_lastJson()])]);
    await _drain(tester);
    _expectLastNewest(ctrl, 'before older page');
    b.older.complete(BCMessagesResult([_msg(r'$old', 'old', 500)], end: ''));
    await tester.runAsync(() => more);
    _expectLastNewest(ctrl, 'after older page');
    expect(ctrl.events.map((e) => e.id), contains(r'$old'));
    await finish(ctrl);
  });

  testWidgets('4b: a second first-page load (retry/reload) landing after "last" keeps it',
      (tester) async {
    final (b, ctrl) = await open(tester);
    final l1 = ctrl.loadMessages();
    b.firstPages[0].complete(BCMessagesResult([_d2(), _d1(), _hello()], end: ''));
    await tester.runAsync(() => l1);
    // Reload while the chat is open (nextToken is reset by the controller on retry).
    ctrl.nextToken = null;
    final l2 = ctrl.loadMessages();
    b.polls.addAll([_tick([redA, redB]), _tick([_lastJson()])]);
    await _drain(tester);
    b.firstPages[1].complete(BCMessagesResult([
      _stub(r'$d2', '@b:localhost', 3000),
      _stub(r'$d1', '@a:localhost', 2000),
      _hello(),
    ], end: ''));
    await tester.runAsync(() => l2);
    _expectLastNewest(ctrl, 'reload landed after last');
    await finish(ctrl);
  });

  testWidgets('4c: two overlapping first-page loads, the earlier one lands last',
      (tester) async {
    final (b, ctrl) = await open(tester);
    final l1 = ctrl.loadMessages();
    ctrl.nextToken = null;
    final l2 = ctrl.loadMessages();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    b.polls.add(_tick([_lastJson()]));
    await _drain(tester);
    final page = [_stub(r'$d2', '@b:localhost', 3000), _hello()];
    b.firstPages[1].complete(BCMessagesResult(page, end: ''));
    await tester.runAsync(() => l2);
    _expectLastNewest(ctrl, 'second load landed');
    b.firstPages[0].complete(BCMessagesResult(page, end: ''));
    await tester.runAsync(() => l1);
    _expectLastNewest(ctrl, 'first load landed last');
    await finish(ctrl);
  });
}
