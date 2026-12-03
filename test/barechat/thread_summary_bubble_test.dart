// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// purpose: REQ-CHAT-058 — the summary under a thread root shows the reply
//   count, the newest reply's sender and preview, and the per-thread unread
//   badge; tapping it opens the thread.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

BCEvent _ev(String id, String body, int ts) => BCEvent(
  id,
  senderId: '@bob:example.org',
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
);

Widget _app(Widget w) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: w)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('summary row shows count, last reply, unread badge and opens', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      _app(
        BCMessageBubble(
          event: _ev(r'$root', 'root text', 1),
          roomId: '!room:example.org',
          outgoing: false,
          canRedactOthers: false,
          reactions: const [],
          resolveMxc: (s) => s,
          onReact: (_) {},
          onDelete: () {},
          threadReplyCount: 7,
          threadLastReply: _ev(r'$last', 'newest reply', 99),
          threadLastReplySenderName: 'Bob',
          threadUnreadCount: 3,
          onOpenThread: () => opened++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('7 replies'), findsWidgets);
    expect(find.textContaining('Bob: newest reply'), findsOneWidget);
    expect(find.textContaining('unread'), findsOneWidget);
    expect(find.text('3 unread'), findsOneWidget);

    await tester.tap(
      find.ancestor(
        of: find.textContaining('Bob: newest reply'),
        matching: find.byType(InkWell),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(opened, 1);
  });

  testWidgets('no unread badge when everything is seen', (tester) async {
    await tester.pumpWidget(
      _app(
        BCMessageBubble(
          event: _ev(r'$root', 'root text', 1),
          roomId: '!room:example.org',
          outgoing: false,
          canRedactOthers: false,
          reactions: const [],
          resolveMxc: (s) => s,
          onReact: (_) {},
          onDelete: () {},
          threadReplyCount: 2,
          onOpenThread: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('unread'), findsNothing);
  });
}
