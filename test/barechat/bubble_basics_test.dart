// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for the bubble-basics pass (B4):
// outgoing bubbles line up on the timeline row's right
// edge and carry no blue strip on their left; a message's
// footer carries no empty "#"/"🔗" icon row; and the
// "Delivered" caption contrasts with the outgoing bubble
// at WCAG AA (>= 4.5:1).
import 'dart:math' show pow;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart'
    show BCInputBar;
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// WCAG 2.x relative luminance — the sRGB linearization
/// the contrast formula is defined over.
double _relativeLuminance(Color color) {
  final argb = color.toARGB32();
  double channel(int value) {
    final scaled = value / 255.0;
    return scaled <= 0.04045
        ? scaled / 12.92
        : pow((scaled + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * channel((argb >> 16) & 0xff) +
      0.7152 * channel((argb >> 8) & 0xff) +
      0.0722 * channel(argb & 0xff);
}

/// WCAG contrast ratio between two opaque colors.
double _contrastRatio(Color a, Color b) {
  final la = _relativeLuminance(a);
  final lb = _relativeLuminance(b);
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

/// The color a partially-transparent foreground actually
/// paints as over an opaque background.
Color _alphaBlend(Color foreground, Color background) {
  final fg = foreground.toARGB32();
  final bg = background.toARGB32();
  final alpha = ((fg >> 24) & 0xff) / 255.0;
  int mix(int shift) {
    final f = (fg >> shift) & 0xff;
    final b = (bg >> shift) & 0xff;
    return (f * alpha + b * (1 - alpha)).round();
  }

  return Color.fromARGB(255, mix(16), mix(8), mix(0));
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // Ephemeral (no dbPath) init — enough for the backend's
    // `userId` calls to be safe (not logged in, but not
    // uninitialized either). Mirrors message_bubble_test.dart.
    await BareChatBackend().init();
    // Widget tests run their own main(), not the app's — so
    // the initializeDateFormatting() call in lib/main.dart
    // never runs here. Without it DateFormat throws for any
    // locale beyond the compiled-in default.
    await initializeDateFormatting();
  });

  BCEvent event(
    String id, {
    String? body,
    BCEventStatus? status,
  }) => BCEvent(
    id,
    senderId: '@alice:example.org',
    senderName: 'Alice',
    body: body,
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: DateTime.now().millisecondsSinceEpoch,
    status: status ?? BCEventStatus.sent,
  );

  Widget bubbleOf(BCEvent e, {bool outgoing = false}) {
    return MaterialApp(
      home: Scaffold(
        body: BCMessageBubble(
          event: e,
          roomId: '!room:example.org',
          outgoing: outgoing,
          canRedactOthers: false,
          reactions: const [],
          resolveMxc: (s) => s,
          isImage: false,
          imageUrl: null,
          encrypted: false,
          isPinned: false,
          ogDataList: const [],
          autoLoadImage: false,
          showCaptions: true,
          onReact: (_) {},
          onDelete: () {},
          onReply: null,
          onEdit: null,
          onOpenThread: null,
          threadReplyCount: 0,
        ),
      ),
    );
  }

  /// Pumps the real chat view and drives one plain-text send
  /// through its own composer, so the timeline holds exactly
  /// one outgoing bubble — the optimistic echo
  /// ChatController.sendText inserts synchronously. The
  /// offline send itself then fails (no server in the test
  /// environment) and the echo settles on an error status;
  /// either way the outgoing bubble is on the timeline.
  Future<void> pumpChatWithOutgoing(WidgetTester tester, String text) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const BCChatView(roomId: '!room:localhost'),
    ));
    // Let L10n's deferred load resolve and the room's initial
    // (offline) loads settle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(
      find.descendant(
        of: find.byType(BCInputBar),
        matching: find.byType(TextField),
      ),
      text,
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('chat_send_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    // The offline send failure itself is caught inside
    // ChatController.sendText (the echo just settles on an
    // error status), but the room's own offline loads can
    // surface unrelated RenderFlex overflows during these
    // pumps — drain those, the way the REQ-MEDIA-052 camera
    // test does, so they don't fail the tests below.
    while (tester.takeException() != null) {
      // Expected offline noise only; nothing under test here.
    }
  }

  group('B4 bubble basics', () {
    testWidgets(
        'an outgoing bubble lines up on the row\'s right edge',
        (tester) async {
      await pumpChatWithOutgoing(tester, 'Hello');
      final body = find.descendant(
        of: find.byType(BCMessageBubble),
        matching: find.text('Hello'),
      );
      expect(body, findsOneWidget);
      final primary =
          Theme.of(tester.element(body)).colorScheme.primary;
      final bubbleBox = find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).color == primary,
      );
      expect(bubbleBox, findsOneWidget);
      // The bubble's colored box must sit on the row's right
      // line (the surface's right edge minus the bubble's own
      // 6px outer padding) — not floating somewhere in the
      // middle of a centred row.
      expect(tester.getRect(bubbleBox).right, closeTo(800 - 6, 1));
    });

    testWidgets(
        'an outgoing bubble carries no blue strip on its left',
        (tester) async {
      await pumpChatWithOutgoing(tester, 'Hello');
      // The strip was a left-bordered Container the timeline
      // wrapped every outgoing bubble in — a 3px primary
      // border down the bubble's left edge. Target a *left-only*
      // border: a plain `Border.all` (e.g. the "sending" outline)
      // is not the strip and must not be mistaken for it.
      final strips = find.byWidgetPredicate(
        (w) {
          if (w is! Container || w.decoration is! BoxDecoration) {
            return false;
          }
          final border = (w.decoration as BoxDecoration).border;
          if (border is! Border) return false;
          return border.left.width > 0 &&
              border.top.width == 0 &&
              border.right.width == 0 &&
              border.bottom.width == 0;
        },
      );
      expect(strips, findsNothing);
    });

    testWidgets(
        'a message footer carries no empty # and link icon row',
        (tester) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'Hello'), outgoing: true),
      );
      await tester.pump();
      // The "#" (copy message ID) and "🔗" (copy permalink)
      // icon pair duplicated the long-press sheet's own
      // Permalink and Copy message ID actions while adding a
      // footer row wider than most short messages.
      expect(find.byIcon(Icons.tag), findsNothing);
      expect(find.byIcon(Icons.link), findsNothing);
    });

    testWidgets(
        'the delivered caption contrasts with the outgoing '
        'bubble at 4.5:1 or better', (tester) async {
      await tester.pumpWidget(
        bubbleOf(
          event('1', body: 'Hello', status: BCEventStatus.sent),
          outgoing: true,
        ),
      );
      await tester.pump();
      final caption = find.textContaining('Delivered');
      expect(caption, findsOneWidget);
      final captionColor = tester.widget<Text>(caption).style!.color!;
      final bubblePrimary =
          Theme.of(tester.element(caption)).colorScheme.primary;
      // The caption paints straight onto the primary bubble,
      // so an alpha-blended caption color is what actually
      // meets the eye — the contrast that has to clear 4.5:1
      // is the painted one, not the un-blended role's.
      final painted = _alphaBlend(captionColor, bubblePrimary);
      expect(_contrastRatio(painted, bubblePrimary), greaterThanOrEqualTo(4.5));
    });
  });
}
