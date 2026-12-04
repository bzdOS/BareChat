// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Are the rows the same width?
//
// The timestamps in the room list do not line up: on a device the same clock
// two rows apart sat about 150 pixels apart. The label inside a row is inside
// an Expanded, so its right edge is that column's right edge — which means the
// rows themselves must be of different widths for the labels to disagree.
//
// So this measures the rows, not the labels. Which of the two things is wrong
// decides where the fix goes, and guessing wrong here means fixing code that
// was never broken.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Finder timeInRow(String roomId) => find.descendant(
  of: find.byKey(ValueKey(roomId)),
  matching: find.byWidgetPredicate(
    (w) =>
        w is Text &&
        w.style?.fontSize == 12 &&
        w.data != null &&
        RegExp(r'^\d{1,2}:\d{2}').hasMatch(w.data!),
    description: 'the timestamp label',
  ),
);

void main() {
  setUpAll(() async {
    // Keeps the widget from reaching a client that does not exist here.
    await BareChatBackend().init();
  });

  testWidgets('row widths and timestamp right edges, side by side', (
    tester,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    BCRoom room(
      String id,
      String name, {
      bool fav = false,
      int notifications = 0,
      BCMembership membership = BCMembership.join,
      bool withEvent = true,
    }) => BCRoom(
      id,
      name: name,
      isFavourite: fav,
      notificationCount: notifications,
      membership: membership,
      latestEvent: withEvent
          ? BCEvent(
              '\$$id',
              senderId: '@a:localhost',
              messageType: 'm.text',
              originServerTs: now,
            )
          : null,
    );

    // A short name and a much longer one: whatever the neighbour's width does
    // to the row is what this is looking for.
    final short = room('!short:localhost', 'Short');
    final long = room(
      '!long:localhost',
      'A room with a considerably longer name than the other',
    );
    // The row shapes the device measurement actually showed misaligned: one
    // carrying badges (favourite + unread mention) and one plain short name.
    // Badges are inserted between the name and the timestamp, so they are the
    // only thing in that row that can push the timestamp off the right edge.
    final badged = room(
      '!badged:localhost',
      'Short',
      fav: true,
      notifications: 3,
    );
    // The two shapes the device list still has that these did not cover: a row
    // that is an invite (a different branch of the same title row) and a row
    // with no last event, which renders NO timestamp at all — if the device
    // measurement walked rows by finding time labels, a row like that is the
    // one that makes two neighbours look misaligned.
    final invited = room(
      '!invited:localhost',
      'Short',
      membership: BCMembership.invite,
    );
    final silent = room('!silent:localhost', 'Short', withEvent: false);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: ListView(
            children: [
              BCChatListItem(
                key: const ValueKey('!short:localhost'),
                room: short,
                onTap: () {},
              ),
              BCChatListItem(
                key: const ValueKey('!long:localhost'),
                room: long,
                onTap: () {},
              ),
              BCChatListItem(
                key: const ValueKey('!badged:localhost'),
                room: badged,
                onTap: () {},
              ),
              BCChatListItem(
                key: const ValueKey('!invited:localhost'),
                room: invited,
                onTap: () {},
              ),
              BCChatListItem(
                key: const ValueKey('!silent:localhost'),
                room: silent,
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final shortTime = tester.getRect(timeInRow('!short:localhost'));
    final longTime = tester.getRect(timeInRow('!long:localhost'));

    // Both rows must have a timestamp to compare.
    expect(timeInRow('!short:localhost'), findsOneWidget);
    expect(timeInRow('!long:localhost'), findsOneWidget);

    // The measurement, turned into the claim. Both labels must END on the same
    // vertical line — their widths may differ by locale, their neighbours may
    // differ by anything, but the column of times is a column.
    final badgedTime = tester.getRect(timeInRow('!badged:localhost'));

    expect(
      tester.getRect(timeInRow('!invited:localhost')).right,
      closeTo(shortTime.right, 0.5),
      reason:
          'an invite row is the same title row on a different branch and '
          'must land on the same timestamp edge',
    );
    expect(
      timeInRow('!silent:localhost'),
      findsNothing,
      reason:
          'a row with no last event has no timestamp — this is why a '
          'measurement that walks rows looking for time labels sees fewer '
          'labels than rows, and must not read the gap as misalignment',
    );

    expect(
      badgedTime.right,
      closeTo(shortTime.right, 0.5),
      reason:
          'a row carrying badges must keep the same timestamp right '
          'edge as a plain one — the badges sit between the name and the '
          'time, which is the only thing that could push it left',
    );

    expect(
      shortTime.right,
      closeTo(longTime.right, 0.5),
      reason:
          'timestamps must share one right edge: '
          'short=${shortTime.right} long=${longTime.right}',
    );
  });
}
