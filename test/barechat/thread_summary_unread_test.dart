// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// purpose: REQ-CHAT-058 — a thread root shows the server's bundled summary
//   (reply count, newest reply) and an unread count kept per thread.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/thread_unread.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

BCEvent _ev(
  String id, {
  int ts = 1,
  String? body,
  Map<String, dynamic>? content,
}) => BCEvent(
  id,
  senderId: '@a:s',
  body: body ?? 'b-$id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
  content: content,
);

BCEvent _threadReply(String id, String rootId) => _ev(
  id,
  content: {
    'm.relates_to': {'rel_type': 'm.thread', 'event_id': rootId},
  },
);

Map<String, dynamic> _rootJson() => {
  'id': r'$root',
  'sender_id': '@a:s',
  'body': 'root',
  'message_type': 'm.text',
  'event_type': 'm.room.message',
  'origin_server_ts': 1,
  'thread_summary': {
    'count': 7,
    'current_user_participated': false,
    'latest_event': {
      'id': r'$last',
      'sender_id': '@b:s',
      'body': 'newest reply',
      'message_type': 'm.text',
      'event_type': 'm.room.message',
      'origin_server_ts': 99,
    },
  },
};

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThreadSeen.resetForTest();
  });

  test('a root parsed from core JSON carries the bundled summary', () {
    final root = BCEvent.fromJson(_rootJson());
    expect(root.threadSummaryCount, 7);
    expect(root.threadSummaryLatest?.id, r'$last');
    expect(root.threadSummaryLatest?.body, 'newest reply');
    expect(root.threadSummaryParticipated, isFalse);
  });

  test('the count is the larger of bundled and loaded, never lower', () {
    final root = BCEvent.fromJson(_rootJson());
    expect(threadReplyCountOf(root, [_ev('r1')]), 7);
    expect(threadReplyCountOf(root, List.generate(9, (i) => _ev('r$i'))), 9);
    expect(threadReplyCountOf(_ev('plain'), [_ev('r1')]), 1);
  });

  test('the newest reply comes from the bundled event when it is newer', () {
    final root = BCEvent.fromJson(_rootJson());
    expect(threadLastReplyOf(root, [_ev('r1', ts: 5)])?.id, r'$last');
    expect(threadLastReplyOf(root, [_ev('r2', ts: 200)])?.id, 'r2');
    expect(threadLastReplyOf(_ev('plain'), const []), isNull);
  });

  test('unread is counted per thread against its own seen position', () {
    // Never opened: everything is unread, except where the user took part.
    expect(threadUnreadCountOf(total: 7, seen: null, participated: false), 7);
    expect(threadUnreadCountOf(total: 7, seen: null, participated: true), 0);
    expect(threadUnreadCountOf(total: 7, seen: 5, participated: false), 2);
    expect(threadUnreadCountOf(total: 7, seen: 7, participated: false), 0);
  });

  test('the loaded reply count uses the m.thread relation only', () {
    final events = [
      _threadReply('r1', r'$root'),
      _threadReply('r2', r'$root'),
      _ev(
        'plain-quote',
        content: {
          'm.relates_to': {
            'm.in_reply_to': {'event_id': r'$root'},
          },
        },
      ),
      _ev(r'$root'),
    ];
    expect(loadedThreadReplyCount(events), 2);
  });

  test('sheet roots include a root named by loaded replies but not loaded', () {
    final reply = _threadReply('r1', r'$hidden');
    final summaryRoot = BCEvent.fromJson(_rootJson());
    final events = [reply, summaryRoot];
    final grouped = {
      r'$hidden': [reply],
    };
    expect(threadSheetRootIds(events, grouped), [r'$hidden', r'$root']);
  });

  test('a get-event answer builds the unloaded root, an error does not', () {
    final root = threadRootFromGetEventJson(
      '{"event_id":"\$hidden","body":"hidden root","sender":"@a:s"}',
      r'$hidden',
    );
    expect(root?.id, r'$hidden');
    expect(root?.senderId, '@a:s');
    expect(root?.body, 'hidden root');
    expect(threadRootFromGetEventJson('{"error":"not found"}', r'$x'), isNull);
    expect(threadRootFromGetEventJson(null, r'$x'), isNull);
    expect(threadRootFromGetEventJson('not json', r'$x'), isNull);
  });

  test(
    'ThreadSeen keeps one position per thread and survives a reload',
    () async {
      await ThreadSeen.ensureLoaded();
      await ThreadSeen.markSeen(r'$t1', 4);
      await ThreadSeen.markSeen(r'$t2', 9);
      expect(ThreadSeen.seenCount(r'$t1'), 4);
      expect(ThreadSeen.seenCount(r'$t2'), 9);
      expect(ThreadSeen.seenCount(r'$t3'), isNull);
      await ThreadSeen.markSeen(r'$t1', 2); // never moves backwards
      expect(ThreadSeen.seenCount(r'$t1'), 4);

      ThreadSeen.resetForTest();
      await ThreadSeen.ensureLoaded();
      expect(ThreadSeen.seenCount(r'$t1'), 4);
      expect(ThreadSeen.seenCount(r'$t2'), 9);
    },
  );
}
