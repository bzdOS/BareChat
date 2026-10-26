// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  BCEvent event(String id) => BCEvent(
        id,
        senderId: '@alice:example.org',
        senderName: 'Alice',
        body: 'hi',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: DateTime.now().millisecondsSinceEpoch,
      );

  testWidgets('Ctrl+M opens the message long-press menu (Reply/React/Copy), '
      'no "Message options" node', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: BCMessageBubble(
          event: event('1'),
          roomId: '!room:example.org',
          outgoing: false,
          reactions: const [],
          resolveMxc: (s) => s,
          onReact: (_) {},
          onDelete: () {},
        ),
      ),
    ));
    await tester.pump();

    // Move focus inside the bubble so the Focus(canRequestFocus:false)
    // wrapper's onKeyEvent actually receives the keystroke.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    // Ctrl+M
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.takeException();

    expect(find.text('Reply'), findsOneWidget);
    expect(find.text('React'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Message options'), findsNothing);
  });
}
