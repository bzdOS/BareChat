// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Reaction panel and reaction summary behaviour on the open-chat screen.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart' show HoverReactionBar;
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The reaction chip is found by its Semantics label (the count and the
// toggle hint live there, not in visible text).
Finder _chipWith(String part) => find.byWidgetPredicate(
  (w) => w is Semantics && (w.properties.label ?? '').contains(part),
);

void main() {
  Future<void> warmUp(WidgetTester t) async {
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const SizedBox(),
      ),
    );
    await t.pumpAndSettle();
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  BCEvent reaction(String id, String key) => BCEvent(
    id,
    senderId: '@bob:example.org',
    eventType: 'm.reaction',
    content: {
      'm.relates_to': {'rel_type': 'm.annotation', 'event_id': '\$m', 'key': key},
    },
  );

  Widget bubbleApp(Locale locale, List<BCEvent> reactions, {double? width}) {
    final bubble = BCMessageBubble(
      event: BCEvent(
        '\$m',
        senderId: '@alice:example.org',
        senderName: 'Alice',
        body: 'hi',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: DateTime.now().millisecondsSinceEpoch,
      ),
      roomId: '!room:example.org',
      outgoing: false,
      canRedactOthers: false,
      reactions: reactions,
      resolveMxc: (s) => s,
      onReact: (_) {},
      onDelete: () {},
    );
    return MaterialApp(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width ?? 400, child: bubble),
        ),
      ),
    );
  }

  testWidgets('reaction count is a localized plural, no duplicate header', (
    t,
  ) async {
    await warmUp(t);
    await t.pumpWidget(bubbleApp(const Locale('ru'), [reaction('1', '👍')]));
    await t.pumpAndSettle();
    await t.pumpWidget(
      bubbleApp(const Locale('ru'), [
        reaction('1', '👍'),
        reaction('2', '👍'),
        reaction('3', '❤️'),
      ]),
    );
    await t.pumpAndSettle();
    expect(_chipWith('3 реакции'), findsWidgets);
    expect(find.textContaining('реакции'), findsNothing);
    expect(find.textContaining('reaction'), findsNothing);
    expect(find.text('Реакции'), findsNothing);
    await t.pumpWidget(bubbleApp(const Locale('ru'), [reaction('1', '👍')]));
    await t.pumpAndSettle();
    expect(_chipWith('1 реакция'), findsOneWidget);
    expect(find.textContaining('реакция'), findsNothing);
  });

  testWidgets('toggle hint is not truncated in a narrow bubble', (t) async {
    await warmUp(t);
    await t.pumpWidget(
      bubbleApp(const Locale('ru'), [reaction('1', '👍')], width: 160),
    );
    await t.pumpAndSettle();
    final chip = _chipWith('Нажмите на реакцию, чтобы переключить');
    expect(chip, findsOneWidget);
    expect(find.text('Нажмите на реакцию, чтобы переключить'), findsNothing);
    // The chip is not clipped: it lies inside the bubble's 160px box.
    final box = t.getRect(chip);
    expect(box.left, greaterThanOrEqualTo(0));
    expect(box.right, lessThanOrEqualTo(160 + 0.5));
    // No visible Text in the bubble is ellipsized or overflowing.
    for (final el in find.byType(RichText).evaluate()) {
      final ro = el.renderObject! as RenderParagraph;
      expect(ro.didExceedMaxLines, isFalse);
      expect(ro.text.toPlainText(), isNot(contains('…')));
    }
  });

  testWidgets('no system selection menu on right click (desktop)', (t) async {
    await warmUp(t);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await t.pumpWidget(bubbleApp(const Locale('en'), []));
    await t.pumpAndSettle();
    final g = await t.createGesture(kind: PointerDeviceKind.mouse, buttons: kSecondaryButton);
    await g.down(t.getCenter(find.text('hi')));
    await g.up();
    await t.pumpAndSettle();
    expect(find.text('Select all'), findsNothing);
    expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  Widget hoverApp({required double top, required ValueChanged<String> onReact}) {
    return MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        appBar: AppBar(title: const Text('room')),
        body: Stack(
          children: [
            Positioned(
              top: top,
              left: 20,
              child: HoverReactionBar(
                outgoing: false,
                onReact: onReact,
                child: const SizedBox(width: 200, height: 40, child: Text('msg')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  testWidgets('hover panel stays inside the visible area and closes on pick', (
    t,
  ) async {
    await warmUp(t);
    final picked = <String>[];
    await t.pumpWidget(hoverApp(top: 0, onReact: picked.add));
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    await mouse.moveTo(t.getCenter(find.text('msg')));
    await t.pumpAndSettle();
    final bar = find.byType(InkWell).first;
    expect(bar, findsOneWidget);
    final bodyTop = t.getBottomLeft(find.byType(AppBar)).dy;
    expect(t.getRect(bar).top, greaterThanOrEqualTo(bodyTop));
    await t.tap(bar);
    await t.pumpAndSettle();
    expect(picked, hasLength(1));
    expect(find.byType(InkWell), findsNothing);
  });
  _bubbleHoverTests();
  _midListHoverTests();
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

void _bubbleHoverTests() {
  testWidgets('copy-plain-text tooltip is gone after picking an emoji', (
    t,
  ) async {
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
    final emoji = find.descendant(
      of: find.byType(HoverReactionBar),
      matching: find.byType(InkWell),
    );
    await t.tap(emoji.first);
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Copy plain text'), findsNothing);
    await mouse.removePointer();
    await t.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('right click on windows opens exactly one app panel', (
    t,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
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
    final mouse = await t.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    final at = t.getCenter(find.textContaining('hello there'));
    await mouse.addPointer(location: at);
    await mouse.moveTo(at);
    await t.pump();
    expect(
      find.byType(HoverReactionBar).evaluate().isNotEmpty &&
          find.descendant(
            of: find.byType(HoverReactionBar),
            matching: find.text('👍'),
          ).evaluate().length >= 1,
      isTrue,
    );
    await t.tapAt(at, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    // exactly one panel: the reactions bar stays, nothing else opens
    expect(find.byType(PopupMenuItem<String>), findsNothing);
    expect(find.text('Select all'), findsNothing);
    expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    final barEmoji = find.descendant(
      of: find.byType(HoverReactionBar),
      matching: find.byType(InkWell),
    );
    expect(barEmoji, findsWidgets);
    debugDefaultTargetPlatformOverride = null;
    await mouse.removePointer();
  });

  testWidgets('reactions hint is not covered by any menu after right click', (
    t,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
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
    final hint = _chipWith('Tap a reaction to toggle');
    expect(hint, findsOneWidget);
    final hintRect = t.getRect(hint);
    final mouse = await t.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    final at = t.getCenter(find.textContaining('hello there'));
    await mouse.addPointer(location: at);
    await t.tapAt(at, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    // The system selection toolbar must not exist at all; the app menu is
    // checked against the hint rectangle too.
    expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    expect(find.text('Select all'), findsNothing);
    for (final m in find.byType(PopupMenuItem<String>).evaluate()) {
      final r = t.getRect(find.byElementPredicate((e) => e == m));
      expect(r.overlaps(hintRect), isFalse, reason: 'menu covers the reaction chip');
    }
    debugDefaultTargetPlatformOverride = null;
    await mouse.removePointer();
  });
}

void _midListHoverTests() {
  testWidgets('hover panel lies fully inside its row and its top is tappable', (
    t,
  ) async {
    final picked = <String>[];
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const SizedBox(),
      ),
    );
    await t.pumpAndSettle();
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          appBar: AppBar(title: const Text('room')),
          body: ListView(
            children: [
              const SizedBox(height: 300),
              HoverReactionBar(
                outgoing: false,
                onReact: picked.add,
                child: const SizedBox(
                  width: 200,
                  height: 60,
                  child: Text('msg'),
                ),
              ),
              const SizedBox(height: 600),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    await mouse.moveTo(t.getCenter(find.text('msg')));
    await t.pumpAndSettle();
    final row = t.getRect(find.byType(HoverReactionBar));
    final emoji = find
        .descendant(
          of: find.byType(HoverReactionBar),
          matching: find.byType(InkWell),
        )
        .first;
    final r = t.getRect(emoji);
    expect(r.top, greaterThanOrEqualTo(row.top));
    expect(r.bottom, lessThanOrEqualTo(row.bottom));
    await t.tapAt(Offset(r.center.dx, r.top + 1));
    await t.pumpAndSettle();
    expect(picked, hasLength(1));
    await mouse.removePointer();
  });
}
