// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The Linux scenario's close_bar step reads the "React" menu item from the
// accessibility tree to decide that the message menu is closed. This pins the
// app side: while the menu is open the node exists, once it is closed (a quick
// reaction picked, then the exit animation done) no node carries the label.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  BCEvent event() => BCEvent(
        '1',
        senderId: '@alice:example.org',
        senderName: 'Alice',
        body: 'hi',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: DateTime.now().millisecondsSinceEpoch,
      );

  testWidgets('no semantics node is labelled React once the message menu closed',
      (tester) async {
    final handle = tester.ensureSemantics();
    final reacted = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: BCMessageBubble(
          event: event(),
          roomId: '!room:example.org',
          outgoing: false,
          reactions: const [],
          resolveMxc: (s) => s,
          onReact: reacted.add,
          onDelete: () {},
        ),
      ),
    ));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.takeException();

    final reactItem = find.semantics.byLabel(RegExp(r'^React(\n|$)'));
    expect(reactItem, findsOneWidget, reason: 'the open menu exposes its React item');

    await tester.tap(find
        .ancestor(of: find.text('\u{1F44D}'), matching: find.byType(InkWell))
        .first);
    await tester.pump();
    await tester.pumpAndSettle();
    tester.takeException();

    expect(reacted, isNotEmpty, reason: 'the quick reaction was really picked');
    expect(find.text('Reply'), findsNothing, reason: 'the menu is gone');
    expect(reactItem, findsNothing, reason: 'a closed menu leaves no React node');
    handle.dispose();
  });
}
