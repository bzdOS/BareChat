// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The generated semantics ids the scenario runner reads must be present in the
// real semantics tree of the widgets they name.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart' show BCInputBar;
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('chatlist.room-preview is the preview text node', (tester) async {
    final handle = tester.ensureSemantics();
    final room = BCRoom('!e:s.org', name: 'Empty', isDirectChat: true);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: BCChatListItem(room: room, onTap: () {})),
      ),
    );
    await tester.pumpAndSettle();
    final finder = find.bySemanticsIdentifier(ChatlistIds.roomPreview);
    expect(finder, findsOneWidget);
    expect(tester.getSemantics(finder).label, contains('No messages yet'));
    handle.dispose();
  });

  testWidgets('chat.message-list and chat.message-bubble are in the tree', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!room:localhost'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(
      find.descendant(
        of: find.byType(BCInputBar),
        matching: find.byType(TextField),
      ),
      'Hello',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('chat_send_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    while (tester.takeException() != null) {}

    final list = find.bySemanticsIdentifier(ChatIds.messageList);
    final bubble = find.bySemanticsIdentifier(ChatIds.messageBubble);
    expect(list, findsOneWidget);
    expect(bubble, findsOneWidget);
    final listRect = tester.getRect(list);
    final bubbleRect = tester.getRect(bubble);
    expect(listRect.size.isEmpty, isFalse);
    expect(listRect.contains(bubbleRect.center), isTrue);
    handle.dispose();
  });
}
