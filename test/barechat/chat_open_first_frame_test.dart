// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Opening a room builds the rows near the screen first and the rows of the
// wide cache around it a slice per frame later, whether the rows are there
// when the list appears or arrive afterwards.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/first_frame_list.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'b3_chat_view_harness.dart';

const _messages = 60;

/// Rows one widening frame may add: [BCFirstFrameList] grows its cache by
/// 500 px a frame and no row here is lower than 50 px.
const _perFrame = 10;

/// Pumps frames until [rows] stops growing and returns the count after each.
Future<List<int>> _frames(WidgetTester tester, Finder rows) async {
  final counts = <int>[];
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    counts.add(tester.widgetList(rows).length);
  }
  return counts;
}

void _expectSlices(List<int> counts) {
  for (var i = 1; i < counts.length; i++) {
    expect(
      counts[i] - counts[i - 1],
      lessThanOrEqualTo(_perFrame),
      reason: 'rows after each frame: $counts',
    );
  }
}

/// A list of 70 px rows in an 800x600 window.
Widget _list(int count) => MaterialApp(
  home: BCFirstFrameList(
    generation: 'room',
    cacheExtent: 2000,
    itemCount: count,
    itemBuilder: (_, i) => SizedBox(key: ValueKey('row $i'), height: 70),
  ),
);

final _listRows = find.byWidgetPredicate(
  (w) => w is SizedBox && w.height == 70,
  skipOffstage: false,
);

class _Backend extends B3ChatBackend {
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    for (var i = 0; i < _messages; i++)
      BCEvent(
        '\$m$i',
        senderId: '@bob:localhost',
        senderName: 'Bob',
        body: 'hello $i',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1700000000000 - i * 60000,
      ),
  ], end: '');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a room opens with the near rows, the far ones follow', (
    tester,
  ) async {
    final rows = find.byType(BCMessageBubble, skipOffstage: false);
    await pumpB3ChatView(tester, _Backend(), frames: 0);
    var first = 0;
    for (var i = 0; i < 100 && first == 0; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      first = tester.widgetList(rows).length;
    }
    final counts = [first, ...await _frames(tester, rows)];
    expect(first, greaterThan(0));
    expect(counts.last, greaterThan(first + 2 * _perFrame), reason: '$counts');
    _expectSlices(counts);
  });

  for (final had in [0, 5]) {
    testWidgets('rows arriving after the list, $had then 60, come in slices', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_list(had));
      await _frames(tester, _listRows);

      await tester.pumpWidget(_list(60));
      final first = tester.widgetList(_listRows).length;
      // 600 px of window and 250 px of default cache.
      expect(first, lessThanOrEqualTo(14));
      final counts = [first, ...await _frames(tester, _listRows)];
      // 600 + 2000 px of 70 px rows.
      expect(counts.last, greaterThanOrEqualTo(37), reason: '$counts');
      _expectSlices(counts);
    });
  }

  testWidgets('a page of older history keeps the rows already built', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_list(60));
    final before = (await _frames(tester, _listRows)).last;

    await tester.pumpWidget(_list(90));
    expect(tester.widgetList(_listRows).length, before);
  });
}
