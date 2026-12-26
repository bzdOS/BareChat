// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What a message shows under the mouse (the reaction bar, the selection
// circle) covers none of it, moves nothing and can still be pressed.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart' show HoverReactionBar;
import 'package:barechat/barechat/ui/widgets/bubble/gestures.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'pump_until.dart';
import 'support/finders.g.dart';

class _Launcher extends UrlLauncherPlatform {
  final List<String> opened = [];
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> canLaunch(String url) async => true;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

const _link = 'https://example.org/page';

class _Seen {
  final List<String> reacted = [];
  int selected = 0;
}

Widget _message(
  _Seen seen, {
  required bool outgoing,
  required String body,
  String id = r'$m',
  bool reacted = false,
}) => HoverReactionBar(
  outgoing: outgoing,
  onReact: seen.reacted.add,
  onReply: () {},
  child: BCMessageBubble(
    event: BCEvent(
      id,
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: body,
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    ),
    roomId: '!room:example.org',
    outgoing: outgoing,
    canRedactOthers: false,
    // a message that follows its sender's previous one has no name above it:
    // its first line is the top of the row
    grouped: true,
    reactions: [
      if (reacted)
        BCEvent(
          r'$r',
          senderId: '@bob:example.org',
          eventType: 'm.reaction',
          content: {
            'm.relates_to': {'event_id': r'$m', 'key': '👍'},
          },
        ),
    ],
    resolveMxc: (s) => s,
    onReact: (_) {},
    onDelete: () {},
    onHoverSelect: () => seen.selected++,
  ),
);

SemanticsHandle? _semantics;

Future<void> _show(WidgetTester t, List<Widget> rows) async {
  _semantics = t.ensureSemantics(); // the elements are found by schema id
  Widget app(Widget body) => MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: Scaffold(appBar: AppBar(), body: body),
  );
  await t.pumpWidget(app(const SizedBox()));
  await pumpUntil(t, () => find.byType(Scaffold).evaluate().isNotEmpty);
  await t.pumpWidget(app(ListView(children: rows)));
  await t.pumpAndSettle();
}

/// The text of the [index]th bubble: the first RichText that holds the link.
Rect _words(WidgetTester t, int index) => t.getRect(
  find
      .descendant(
        of: ChatFinders.messageBubble.at(index),
        matching: find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains(_link),
        ),
      )
      .first,
);

/// Points at [at] as a hand does, and clicks there.
Future<void> _click(WidgetTester t, TestGesture mouse, Offset at) async {
  await mouse.moveTo(at);
  await t.pumpAndSettle();
  await mouse.down(at);
  await mouse.up();
  await t.pump(const Duration(milliseconds: 400));
  await t.pumpAndSettle();
}

/// The bubble a tooltip draws with its message.
Finder _tipOf(String message) => find.byWidgetPredicate(
  (w) => w is RichText && w.text.toPlainText() == message,
);

Future<TestGesture> _mouse(WidgetTester t) async {
  final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(795, 5));
  return mouse;
}

void main() {
  late _Launcher launcher;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
  });

  Future<void> end(WidgetTester t, TestGesture mouse) async {
    await mouse.removePointer();
    await t.pumpAndSettle(const Duration(seconds: 3));
    _semantics!.dispose();
  }

  // where on the link: its first letters, its middle
  for (final outgoing in [false, true]) {
    final whose = outgoing ? 'own' : "another's";
    for (final first in [false, true]) {
      final where = first ? 'the first message of the list' : 'a message';
      testWidgets('the link of $whose one-line message is clickable, $where', (
        t,
      ) async {
        final seen = _Seen();
        await _show(t, [
          if (!first) const SizedBox(height: 200),
          _message(seen, outgoing: outgoing, body: _link),
          const SizedBox(height: 900),
        ]);
        final before = t.getRect(ChatFinders.messageBubble);
        final mouse = await _mouse(t);
        final words = _words(t, 0);
        await _click(t, mouse, words.topLeft + const Offset(2, 2));
        await _click(t, mouse, words.center);
        expect(launcher.opened, [_link, _link]);
        expect(t.getRect(ChatFinders.messageBubble), before);
        expect(ChatFinders.quickReaction, findsWidgets);
        final buttons = ChatFinders.quickReaction.evaluate().length;
        for (var i = 0; i < buttons; i++) {
          final button = t.getRect(ChatFinders.quickReaction.at(i));
          final words = t.getRect(find.byType(HoverSelectRegion));
          expect(button.overlaps(words.deflate(1)), isFalse);
        }
        await end(t, mouse);
        expect(ChatFinders.quickReaction, findsNothing);
      });
    }

    testWidgets('the bar over $whose message can be pointed at and pressed', (
      t,
    ) async {
      final seen = _Seen();
      await _show(t, [
        const SizedBox(height: 200),
        _message(seen, outgoing: outgoing, body: _link),
        const SizedBox(height: 900),
      ]);
      final mouse = await _mouse(t);
      await mouse.moveTo(_words(t, 0).center);
      await t.pumpAndSettle();
      // a button of the bar says its name when pointed at
      final reply = L10nEn().reply;
      await mouse.moveTo(t.getCenter(ChatFinders.hoverReply));
      await t.pump(const Duration(seconds: 2));
      expect(_tipOf(reply), findsOneWidget);
      await _click(t, mouse, t.getCenter(ChatFinders.quickReaction.first));
      expect(seen.reacted, hasLength(1));
      expect(launcher.opened, isEmpty);
      await end(t, mouse);
    });
  }

  for (final outgoing in [false, true]) {
    final whose = outgoing ? 'own' : "another's";
    testWidgets('the selection circle by $whose message covers no words and '
        'can be pressed', (t) async {
      final seen = _Seen();
      await _show(t, [
        const SizedBox(height: 200),
        _message(seen, outgoing: outgoing, body: _link),
        const SizedBox(height: 900),
      ]);
      final mouse = await _mouse(t);
      await mouse.moveTo(_words(t, 0).center);
      await t.pumpAndSettle();
      final circle = ChatFinders.hoverSelect;
      expect(t.getRect(circle).overlaps(_words(t, 0)), isFalse);
      await _click(t, mouse, t.getCenter(circle));
      expect(seen.selected, 1);
      expect(launcher.opened, isEmpty);
      await end(t, mouse);
    });
  }

  for (final outgoing in [false, true]) {
    final whose = outgoing ? 'own' : "other's";
    testWidgets('two $whose one-line links: from below, over the first, to '
        'the second', (t) async {
      final seen = _Seen();
      await _show(t, [
        const SizedBox(height: 200),
        _message(seen, outgoing: outgoing, body: '$_link/1', id: r'$1'),
        _message(seen, outgoing: outgoing, body: '$_link/2', id: r'$2'),
        const SizedBox(height: 900),
      ]);
      final mouse = await _mouse(t);
      // the foot of the upper link, the part nearest to the message below
      final upper = _words(t, 0).bottomLeft + const Offset(30, -1);
      final lower = Offset(upper.dx, _words(t, 1).center.dy);
      // up through the lower link into the upper one, step by step
      await mouse.moveTo(Offset(lower.dx, lower.dy + 100));
      for (var y = lower.dy + 40; y > upper.dy; y -= 4) {
        await mouse.moveTo(Offset(lower.dx, y));
        await t.pumpAndSettle();
        // wherever the pointer is, no bar lies on the other message
        if (y < _words(t, 0).bottom + 6) continue;
        final above = t.getRect(find.byType(HoverSelectRegion).first);
        for (var i = 0; i < ChatFinders.quickReaction.evaluate().length; i++) {
          final button = t.getRect(ChatFinders.quickReaction.at(i));
          expect(button.overlaps(above.deflate(1)), isFalse, reason: '$button');
        }
      }
      await mouse.moveTo(upper);
      await t.pumpAndSettle();
      // no bar stayed behind over the upper message
      final above = t.getRect(find.byType(HoverSelectRegion).first);
      final count = ChatFinders.quickReaction.evaluate().length;
      for (var i = 0; i < count; i++) {
        final button = t.getRect(ChatFinders.quickReaction.at(i));
        expect(button.overlaps(above.deflate(1)), isFalse, reason: '$button');
      }
      await _click(t, mouse, upper);
      expect(launcher.opened, ['$_link/1']);
      await end(t, mouse);
    });

    testWidgets('the bar by $whose short message covers no message, and the '
        'selection circle stands apart', (t) async {
      final seen = _Seen();
      await _show(t, [
        const SizedBox(height: 200),
        for (var i = 0; i < 3; i++)
          _message(seen, outgoing: outgoing, body: 'ok', id: '\$$i'),
        const SizedBox(height: 900),
      ]);
      final bubbles = [
        for (var i = 0; i < 3; i++)
          t.getRect(find.byType(HoverSelectRegion).at(i)),
      ];
      final mouse = await _mouse(t);
      await mouse.moveTo(bubbles[1].center);
      await t.pumpAndSettle();
      final circle = t.getRect(ChatFinders.hoverSelect);
      final count = ChatFinders.quickReaction.evaluate().length;
      expect(count, greaterThan(0));
      for (var i = 0; i < count; i++) {
        final button = t.getRect(ChatFinders.quickReaction.at(i));
        for (final bubble in bubbles) {
          expect(button.overlaps(bubble), isFalse, reason: '$button $bubble');
        }
        expect(button.overlaps(circle), isFalse, reason: '$button $circle');
        // beside its bubble, level with it
        expect(button.top, greaterThanOrEqualTo(bubbles[1].top));
        expect(button.bottom, lessThanOrEqualTo(bubbles[1].bottom));
        expect(
          outgoing
              ? button.right <= circle.left
              : button.left >= bubbles[1].right,
          isTrue,
          reason: '$button',
        );
      }
      // from the bubble over to the farthest button: the bar stays
      final first = t.getCenter(
        ChatFinders.quickReaction.at(outgoing ? 0 : count - 1),
      );
      final from = bubbles[1].center;
      for (var i = 1; i <= 40; i++) {
        await mouse.moveTo(
          Offset.lerp(from, Offset(first.dx, from.dy), i / 40)!,
        );
        await t.pump();
      }
      await _click(t, mouse, first);
      expect(seen.reacted, hasLength(1));
      // and the circle is still to be had
      await mouse.moveTo(const Offset(795, 5));
      await t.pumpAndSettle();
      await mouse.moveTo(bubbles[1].center);
      await t.pumpAndSettle();
      await _click(t, mouse, t.getCenter(ChatFinders.hoverSelect));
      expect(seen.selected, 1);
      await end(t, mouse);
    });

    testWidgets('a window too narrow for the bar beside $whose message puts '
        'it above', (t) async {
      t.view.physicalSize = const Size(360, 700);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final seen = _Seen();
      await _show(t, [
        const SizedBox(height: 200),
        // no link: its card does not fit the test font at this width
        _message(seen, outgoing: outgoing, body: 'see you at seven then'),
        const SizedBox(height: 900),
      ]);
      final bubble = t.getRect(find.byType(HoverSelectRegion));
      final mouse = await _mouse(t);
      await mouse.moveTo(bubble.center);
      await t.pumpAndSettle();
      final count = ChatFinders.quickReaction.evaluate().length;
      for (var i = 0; i < count; i++) {
        final button = t.getRect(ChatFinders.quickReaction.at(i));
        expect(button.bottom, lessThanOrEqualTo(bubble.top));
        expect(button.left, greaterThanOrEqualTo(0));
        expect(button.right, lessThanOrEqualTo(360));
      }
      await _click(t, mouse, t.getCenter(ChatFinders.quickReaction.first));
      expect(seen.reacted, hasLength(1));
      await end(t, mouse);
    });
  }

  testWidgets('the bar leaves with a scroll and a dialog, and the mouse '
      'brings it back', (t) async {
    final seen = _Seen();
    await _show(t, [
      const SizedBox(height: 200),
      _message(seen, outgoing: false, body: _link),
      const SizedBox(height: 900),
    ]);
    final mouse = await _mouse(t);
    final at = _words(t, 0).center;
    await mouse.moveTo(at);
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsWidgets);

    await t.drag(find.byType(ListView), const Offset(0, -60));
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsNothing);
    expect(ChatFinders.hoverSelect, findsNothing);
    await mouse.moveTo(at - const Offset(0, 60));
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsWidgets);
    expect(ChatFinders.hoverSelect, findsOneWidget);

    showDialog<void>(
      context: t.element(find.byType(ListView)),
      useRootNavigator: false,
      builder: (_) => const AlertDialog(),
    );
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsNothing);
    expect(ChatFinders.hoverSelect, findsNothing);
    await end(t, mouse);
  });

  testWidgets('after a reaction is put or taken back the bar stays away '
      'until the mouse leaves the message', (t) async {
    final seen = _Seen();
    await _show(t, [
      const SizedBox(height: 200),
      _message(seen, outgoing: false, body: _link, reacted: true),
    ]);
    final mouse = await _mouse(t);
    final words = _words(t, 0).center;

    // chosen in the bar
    await mouse.moveTo(words);
    await t.pumpAndSettle();
    final emoji = t.getCenter(ChatFinders.quickReaction.first);
    await mouse.moveTo(emoji);
    await t.pumpAndSettle();
    await mouse.down(emoji);
    await mouse.up();
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsNothing);
    await mouse.moveTo(words);
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsNothing);
    await mouse.moveTo(const Offset(5, 590));
    await t.pumpAndSettle();
    await mouse.moveTo(words);
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsWidgets);

    // the reaction under the message
    final chip = t.getCenter(ChatFinders.reactionChip);
    await mouse.moveTo(chip);
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsWidgets);
    await mouse.down(chip);
    await mouse.up();
    // the bubble waits for a second press before the chip gets this one
    await t.pump(kDoubleTapTimeout);
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsNothing);
    await mouse.moveTo(words);
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsNothing);
    await mouse.moveTo(const Offset(5, 590));
    await t.pumpAndSettle();
    await mouse.moveTo(words);
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsWidgets);

    // a press on the words is no choice
    await mouse.down(words);
    await mouse.up();
    await t.pumpAndSettle();
    expect(ChatFinders.quickReaction, findsWidgets);
    await end(t, mouse);
  });

  testWidgets('a message taller than the list keeps the bar in sight', (
    t,
  ) async {
    final seen = _Seen();
    final body = [_link, for (var i = 0; i < 60; i++) 'line $i'].join('\n\n');
    await _show(t, [_message(seen, outgoing: false, body: body)]);
    final mouse = await _mouse(t);
    final words = _words(t, 0);
    await _click(t, mouse, words.topLeft + const Offset(2, 8));
    expect(launcher.opened, [_link]);
    final list = t.getRect(find.byType(ListView));
    final button = t.getRect(ChatFinders.quickReaction.first);
    expect(list.contains(button.center), isTrue);
    await _click(t, mouse, button.center);
    expect(seen.reacted, hasLength(1));
    await end(t, mouse);
  });
}
