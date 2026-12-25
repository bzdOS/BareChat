// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A single-line message bubble is one text line + one time line + padding,
// with no empty band under the time/status line.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _app(bool outgoing) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: Scaffold(
    body: ListView(children: [Align(
      alignment: Alignment.topLeft,
      child: BCMessageBubble(
        key: const Key('bubble'),
        event: BCEvent(
          '\$m',
          senderId: '@bc_test_a1:example.org',
          senderName: 'Alice',
          body: 'hello there',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
        ),
        roomId: '!room:example.org',
        outgoing: outgoing,
        canRedactOthers: false,
        reactions: const [],
        resolveMxc: (s) => s,
        onReact: (_) {},
        onDelete: () {},
      ),
    ),
  ]),
  ),
);

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  for (final outgoing in [false, true]) {
    testWidgets('single-line bubble has no empty band (outgoing=$outgoing)',
        (t) async {
      // First pump warms up deferred l10n loading.
      await t.pumpWidget(_app(outgoing));
      await t.pumpAndSettle();
      await t.pumpWidget(_app(outgoing));
      await t.pumpAndSettle();
      final bodyFinder = find.text('hello there');
      final bodyH = t.getSize(bodyFinder).height;
      final timeFinder = find.byKey(ChatKeys.bcTimestampText);
      expect(timeFinder, findsOneWidget);
      final timeH = t.getSize(timeFinder).height;
      // The painted bubble: nearest ancestor box of the body that has a fill.
      final fills = find
          .ancestor(of: bodyFinder, matching: find.byType(DecoratedBox))
          .evaluate()
          .where((e) {
        final d = (e.widget as DecoratedBox).decoration;
        return d is BoxDecoration && d.color != null;
      });
      expect(fills, isNotEmpty);
      final bubbleH = t.getSize(find.byWidget(fills.first.widget)).height;
      // Budget: body line + time line + the footer's 2dp top gap + the
      // bubble's own vertical padding (at most 13 above and below).
      final budget = bodyH + timeH + 2 + 2 * 13;
      expect(bubbleH, lessThanOrEqualTo(budget),
          reason: 'bubble $bubbleH tall, body line $bodyH, time line $timeH');
    });
  }
}
