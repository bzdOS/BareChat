// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Russian half of the body-count hint test (one locale per process: a second
// deferred locale load never completes under the fake-async test zone).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart' show HoverReactionBar;
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

int _n = 0;
BCMessageBubble _bubble() => BCMessageBubble(
  event: BCEvent(
    '\$m${_n++}',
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
  reactions: const [],
  resolveMxc: (s) => s,
  onReact: (_) {},
  onDelete: () {},
);

Widget _app(Locale locale, Widget body) => MaterialApp(
  locale: locale,
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.only(top: 100, left: 20),
        child: body,
      ),
    ),
  ),
);

Future<void> _warm(WidgetTester t, Locale locale, Widget body) async {
  await t.pumpWidget(_app(locale, const SizedBox()));
  // Deferred locale libraries load in real time, not fake-async time.
  for (var i = 0; i < 20 && find.byType(Scaffold).evaluate().isEmpty; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await t.pump();
  }
  await t.pumpAndSettle();
  await t.pumpWidget(_app(locale, body));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  for (final c in [(const Locale('ru'), '2 слова · 11 символов')]) {
    testWidgets('body count is a semantics hint, no Tooltip (${c.$1})', (
      t,
    ) async {
      await _warm(t, c.$1, SizedBox(width: 300, child: _bubble()));
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(700, 500));
      await mouse.moveTo(t.getCenter(find.byType(BCMessageBubble)));
      await t.pump(const Duration(seconds: 2));
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Tooltip &&
              (w.message ?? '').contains(RegExp(r'\d+ (words?|слов)')),
        ),
        findsNothing,
      );
      expect(find.text(c.$2), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.hint == c.$2,
        ),
        findsOneWidget,
      );
      await mouse.removePointer();
      await t.pumpAndSettle(const Duration(seconds: 3));
    });
  }
}
