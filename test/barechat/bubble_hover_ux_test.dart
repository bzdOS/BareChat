// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Three hover defects on message bubbles: a word/character-count Tooltip
// over the body, a grey hover box around the timestamp row, and a reaction
// pill cut off at its right end.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart' show HoverReactionBar;
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

import 'pump_until.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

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
  await pumpUntil(t, () => find.byType(Scaffold).evaluate().isNotEmpty);
  await t.pumpAndSettle();
  await t.pumpWidget(_app(locale, body));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  for (final c in [(const Locale('en'), '2 words · 11 characters')]) {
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

  testWidgets('hovering the timestamp row paints no box in the bubble', (
    t,
  ) async {
    await _warm(t, const Locale('en'), SizedBox(width: 300, child: _bubble()));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    await mouse.moveTo(
      t.getCenter(find.byKey(ChatKeys.bcTimestampText)),
    );
    await t.pump(const Duration(milliseconds: 300));
    final inks = find.ancestor(
      of: find.byKey(ChatKeys.bcTimestampText),
      matching: find.byType(InkWell),
    );
    expect(inks, findsWidgets);
    for (final w in t.widgetList<InkWell>(inks)) {
      // A null hoverColor falls back to the theme's grey hover fill, which
      // paints the whole 48dp tap box.
      expect(w.hoverColor, isNotNull);
      expect(w.hoverColor!.a, 0);
    }
    await mouse.removePointer();
    await t.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('reaction pill is not cut off by a short bubble', (t) async {
    await _warm(
      t,
      const Locale('en'),
      HoverReactionBar(
        outgoing: false,
        onReact: (_) {},
        onReply: () {},
        child: const SizedBox(width: 60, height: 40),
      ),
    );
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    await mouse.moveTo(t.getCenter(find.byType(SizedBox).last));
    await t.pump();
    final pill = find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).boxShadow != null,
    );
    expect(pill, findsOneWidget);
    final pillRect = t.getRect(pill);
    final replyRect = t.getRect(findGlyph(BCIcons.reply));
    final screen = Offset.zero & t.view.physicalSize / t.view.devicePixelRatio;
    // Not cut to the size of the bubble: the whole pill is on the screen, and
    // the reply icon plus its padding sits inside the pill's right end.
    expect(pillRect.width, greaterThan(60));
    expect(screen.expandToInclude(pillRect), screen);
    expect(replyRect.right + 3 + 4, lessThanOrEqualTo(pillRect.right + 0.01));
    // The reply arrow is reachable at its position.
    expect(findGlyph(BCIcons.reply).hitTestable(), findsOneWidget);
    await mouse.removePointer();
    await t.pumpAndSettle(const Duration(seconds: 3));
  });
}
