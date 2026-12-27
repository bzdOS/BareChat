// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// purpose: REQ-CHAT-058 — the thread screen asks the server for the thread's
//   replies (paged), shows them, and sends a threaded read receipt on open.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/thread_unread.dart';
import 'package:barechat/barechat/ui/widgets/day_divider.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/thread_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!room:example.org';

class _Backend implements MatrixBackend {
  @override
  String? get userId => '@me:example.org';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _root() => BCEvent(
  r'$root',
  senderId: '@alice:example.org',
  senderName: 'Alice',
  body: 'thread root',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1,
  content: {
    'body': 'thread root',
    'message_type': 'm.text',
    BCEvent.threadSummaryContentKey: {'count': 3},
  },
);

Map<String, dynamic> _reply(String id, int ts, String body) => {
  'id': id,
  'sender_id': '@bob:example.org',
  'sender_name': 'Bob',
  'body': body,
  'message_type': 'm.text',
  'event_type': 'm.room.message',
  'origin_server_ts': ts,
};

Future<ChatController> _pump(
  WidgetTester tester, {
  required Future<BCThreadPage> Function(String?) loadPage,
  required Future<void> Function(String) sendThreadRead,
}) async {
  BareChatBackend.injectTestBackend(_Backend());
  final ctrl = ChatController(_roomId, BareChatBackend());
  final root = _root();
  ctrl.events = [root];
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCThreadView(
        roomId: _roomId,
        rootEvent: root,
        controller: ctrl,
        resolveMxc: (s) => s,
        currentUserId: '@me:example.org',
        loadPage: loadPage,
        sendThreadRead: sendThreadRead,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ctrl;
}

Future<void> _teardown(WidgetTester tester, ChatController ctrl) async {
  await tester.pumpWidget(const SizedBox());
  ctrl.dispose();
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThreadSeen.resetForTest();
  });
  tearDown(BareChatBackend.resetBackend);

  testWidgets('each day of a thread is named once', (tester) async {
    final late = DateTime(2024, 3, 5, 12).millisecondsSinceEpoch;
    final ctrl = await _pump(
      tester,
      loadPage: (_) async => BCThreadPage(
        events: [_reply(r'$r1', 2, 'same day'), _reply(r'$r2', late, 'later')],
      ),
      sendThreadRead: (_) async {},
    );
    expect(find.byType(BCDayDivider), findsNWidgets(2));
    expect(find.text('March 5, 2024'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('March 5, 2024')).dy,
      lessThan(tester.getTopLeft(find.text('later', findRichText: true)).dy),
    );
    await _teardown(tester, ctrl);
  });

  testWidgets('replies come from the server, page by page, in order', (
    tester,
  ) async {
    final asked = <String?>[];
    final ctrl = await _pump(
      tester,
      loadPage: (from) async {
        asked.add(from);
        return from == null
            ? BCThreadPage(
                events: [
                  _reply(r'$r3', 30, 'third'),
                  _reply(r'$r2', 20, 'second'),
                ],
                nextBatch: 'tok1',
              )
            : BCThreadPage(events: [_reply(r'$r1', 10, 'first')]);
      },
      sendThreadRead: (_) async {},
    );
    expect(asked, [null]);
    expect(find.text('second', findRichText: true), findsOneWidget);
    expect(find.text('third', findRichText: true), findsOneWidget);
    expect(find.text('first', findRichText: true), findsNothing);

    await tester.tap(find.text('Load earlier replies'));
    await tester.pumpAndSettle();
    expect(asked, [null, 'tok1']);
    expect(find.text('first', findRichText: true), findsOneWidget);
    expect(find.text('Load earlier replies'), findsNothing);
    // Oldest above newest.
    expect(
      tester.getTopLeft(find.text('first', findRichText: true)).dy,
      lessThan(tester.getTopLeft(find.text('second', findRichText: true)).dy),
    );
    expect(
      tester.getTopLeft(find.text('second', findRichText: true)).dy,
      lessThan(tester.getTopLeft(find.text('third', findRichText: true)).dy),
    );
    await _teardown(tester, ctrl);
  });

  testWidgets(
    'opening the thread sends a threaded receipt for its newest reply',
    (tester) async {
      final sent = <String>[];
      final ctrl = await _pump(
        tester,
        loadPage: (_) async => BCThreadPage(
          events: [_reply(r'$r2', 20, 'second'), _reply(r'$r1', 10, 'first')],
        ),
        sendThreadRead: (id) async => sent.add(id),
      );
      expect(sent, [r'$r2']);
      // The root's bundled summary says 3, more than the 2 returned: the seen
      // position is the larger count.
      expect(ThreadSeen.seenCount(r'$root'), 3);
      await _teardown(tester, ctrl);
    },
  );

  testWidgets('a failed load says so and can be retried', (tester) async {
    var calls = 0;
    final ctrl = await _pump(
      tester,
      loadPage: (_) async {
        calls++;
        if (calls == 1) throw Exception('server unreachable');
        return BCThreadPage(events: [_reply(r'$r1', 10, 'first')]);
      },
      sendThreadRead: (_) async {},
    );
    expect(find.textContaining('server unreachable'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('server unreachable'), findsNothing);
    expect(find.text('first', findRichText: true), findsOneWidget);
    await _teardown(tester, ctrl);
  });
}
