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

    final shortRow = tester.getRect(
      find.byKey(const ValueKey('!short:localhost')),
    );
    final longRow = tester.getRect(
      find.byKey(const ValueKey('!long:localhost')),
    );
    final shortTime = tester.getRect(timeInRow('!short:localhost'));
    final longTime = tester.getRect(timeInRow('!long:localhost'));

    // ignore: avoid_print
    print(
      'WIDTHS shortRow=${shortRow.width.toStringAsFixed(1)} '
      'longRow=${longRow.width.toStringAsFixed(1)} '
      'viewport=${tester.getSize(find.byType(ListView)).width.toStringAsFixed(1)}',
    );
    // ignore: avoid_print
    print(
      'EDGES shortTimeRight=${shortTime.right.toStringAsFixed(1)} '
      'longTimeRight=${longTime.right.toStringAsFixed(1)}',
    );

    // The row the timestamp actually sits in: if it is narrower than the row it
    // lives in, the gap is inside the row and the flexible neighbour is what
    // moved the label.
    Rect rowOf(Finder time) => tester.getRect(
      find.ancestor(of: time, matching: find.byType(Row)).first,
    );
    // ignore: avoid_print
    print(
      'ROWS containing shortW=${rowOf(timeInRow('!short:localhost')).width.toStringAsFixed(1)} '
      'longW=${rowOf(timeInRow('!long:localhost')).width.toStringAsFixed(1)}',
    );

    // Every Row between the row and its timestamp, widest scope last. The
    // first one is the outermost, so the one that owns the Spacer is only
    // identified by its rect: it must span the item's inner width, and the
    // label's right edge must equal its right edge.
    List<String> ancestorsOf(String roomId) {
      final rows = find
          .ancestor(of: timeInRow(roomId), matching: find.byType(Row))
          .evaluate()
          .toList();
      return [
        for (final e in rows)
          () {
            final r = tester.getRect(find.byElementPredicate((x) => x == e));
            return 'w=${r.width.toStringAsFixed(1)} right=${r.right.toStringAsFixed(1)}';
          }(),
      ];
    }

    // ignore: avoid_print
    print('ANCESTORS short=${ancestorsOf('!short:localhost')}');
    // ignore: avoid_print
    print('ANCESTORS long=${ancestorsOf('!long:localhost')}');

    // The children of the row that holds the timestamp, one level down. This
    // is what differs between the two rows: the geometry around the label is
    // identical, so whatever sits next to it is the thing to name.
    List<String> childrenOf(String roomId) {
      final row = find
          .ancestor(of: timeInRow(roomId), matching: find.byType(Row))
          .first;
      final kids = find
          .descendant(of: row, matching: find.byType(Row))
          .evaluate()
          .toList();
      return [
        for (final k in kids)
          () {
            final w = k.widget;
            if (w is! Row) return w.runtimeType.toString();
            return 'Row(mainAxisSize=${w.mainAxisSize}, children=${w.children.length})';
          }(),
      ];
    }

    List<String> directChildren(String roomId) {
      final row = find
          .ancestor(of: timeInRow(roomId), matching: find.byType(Row))
          .first;
      final w = tester.widget<Row>(row);
      return [
        for (final c in w.children)
          () {
            if (c is Text) return 'Text("${c.data ?? ''}")';
            if (c is Flexible) {
              final inner = c.child;
              return 'Flexible(flex=${c.flex}, fit=${c.fit}, '
                  'child=${inner.runtimeType}${inner is Text ? " \"${inner.data ?? ''}\"" : ""})';
            }
            return '${c.runtimeType}${c is Tooltip ? "(msg)" : ""}';
          }(),
      ];
    }

    // ignore: avoid_print
    print('DIRECT short=${directChildren('!short:localhost')}');
    // ignore: avoid_print
    print('DIRECT long=${directChildren('!long:localhost')}');

    // ignore: avoid_print
    print('CHILDREN short=${childrenOf('!short:localhost')}');
    // ignore: avoid_print
    print('CHILDREN long=${childrenOf('!long:localhost')}');

    // Which text is actually being measured. A finder that matches "some 12px
    // time-shaped string" can pick a different widget in each row, and then the
    // two numbers describe two different things.
    String textOf(String roomId) =>
        tester.widget<Text>(timeInRow(roomId)).data ?? '';
    // ignore: avoid_print
    print(
      'MATCHED short="${textOf('!short:localhost')}" '
      'long="${textOf('!long:localhost')}" '
      'shortCount=${timeInRow('!short:localhost').evaluate().length} '
      'longCount=${timeInRow('!long:localhost').evaluate().length}',
    );

    // The measurement decides which half is wrong, and it is printed before
    // anything is asserted: a failing assert would hide the numbers that say
    // why. What is asserted here is only that both rows have a timestamp to
    // compare — the alignment question is left to the numbers above, because
    // asserting it here would make this instrument fail for the very thing it
    // exists to measure.
    expect(timeInRow('!short:localhost'), findsOneWidget);
    expect(timeInRow('!long:localhost'), findsOneWidget);

    // The measurement, turned into the claim. Both labels must END on the same
    // vertical line — their widths may differ by locale, their neighbours may
    // differ by anything, but the column of times is a column.
    final badgedTime = tester.getRect(timeInRow('!badged:localhost'));
    print(
      'EDGES badgedTimeRight=${badgedTime.right.toStringAsFixed(1)} '
      'short=${shortTime.right.toStringAsFixed(1)} '
      'long=${longTime.right.toStringAsFixed(1)}',
    );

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
