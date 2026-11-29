// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A mouse resting on the message body must not pop a "Copy plain text"
// tooltip over the bubble; the hint stays as a semantics hint and the copy
// action stays in the message menu.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart' show HoverReactionBar;
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('hovering the body shows no copy-plain-text tooltip', (t) async {
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const SizedBox(),
      ),
    );
    await t.pumpAndSettle();
    await t.pumpWidget(_hoverBubbleApp((_) {}));
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    await mouse.moveTo(t.getCenter(find.textContaining('hello there')));
    await t.pump(const Duration(seconds: 2));
    expect(find.text('Copy plain text'), findsNothing);
    expect(find.text('Копировать обычный текст'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is Tooltip && w.message == 'Copy plain text',
      ),
      findsNothing,
    );
    // The screen-reader hint is kept.
    expect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.hint == 'Copy plain text',
      ),
      findsOneWidget,
    );
    await mouse.removePointer();
    await t.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('copy action stays reachable from the message menu', (t) async {
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const SizedBox(),
      ),
    );
    await t.pumpAndSettle();
    await t.pumpWidget(_hoverBubbleApp((_) {}));
    await t.pumpAndSettle();
    // Same onLongPress callback the touch gesture reaches, triggered via
    // semantics to dodge SelectionArea in the gesture arena.
    final semantics = t.ensureSemantics();
    final node = t.getSemantics(find.textContaining('hello there'));
    t.binding.pipelineOwner.semanticsOwner!.performAction(
      node.id,
      SemanticsAction.longPress,
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    t.takeException(); // known unrelated sheet overflow
    expect(find.text('Copy as plain text'), findsOneWidget);
    semantics.dispose();
  });
}

// Hover bar wrapping a real bubble, as the chat screen does.
Widget _hoverBubbleApp(void Function(String) onReact) {
  final bubble = BCMessageBubble(
    event: BCEvent(
      '\$m',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: 'hello there',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    ),
    roomId: '!room:example.org',
    outgoing: false,
    canRedactOthers: false,
    reactions: [
      BCEvent(
        '\$r',
        senderId: '@bob:example.org',
        eventType: 'm.reaction',
        content: {
          'm.relates_to': {
            'rel_type': 'm.annotation',
            'event_id': '\$m',
            'key': '👍',
          },
        },
      ),
    ],
    resolveMxc: (s) => s,
    onReact: (_) {},
    onDelete: () {},
  );
  return MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: Scaffold(
      appBar: AppBar(title: const Text('room')),
      body: Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.only(top: 100, left: 20),
          child: SizedBox(
            width: 300,
            child: HoverReactionBar(
              outgoing: false,
              onReact: onReact,
              child: bubble,
            ),
          ),
        ),
      ),
    ),
  );
}

