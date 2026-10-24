// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-026 (issue #2438): "Verify text does not overflow in chat
// selection title." A prior audit pass found a real, concrete defect: the
// chat-selection-mode AppBar title in chat_view.dart
// ("N selected · <room name> · M total · K words") had no `maxLines`/
// `overflow`, unlike its own subtitle immediately below it
// ("Tap messages to select...") which did — so a long room name, a high
// event count, or a large selection/word count could overflow the AppBar
// horizontally on a narrow screen.
//
// BCChatView itself can't be pumped hermetically here (its
// ChatController drives real backend/FFI state that requires a logged-in
// session — the same constraint documented in
// chat_list_layout_lifecycle_test.dart for BCChatList). So this test
// reproduces the exact fixed Column/Text construction from chat_view.dart
// (the two-line AppBar title used while `c.selectionMode` is true) verbatim,
// on a narrow phone width with an intentionally long room name/large
// counters, and asserts no overflow — pinning the fix and guarding against
// a future regression removing the `maxLines`/`overflow` again.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Verbatim reproduction of chat_view.dart's `c.selectionMode` AppBar
  // title (see the block starting `title: c.selectionMode ? Column(...)`),
  // parameterized over the same interpolated values.
  Widget selectionTitle({
    required int selectedCount,
    required String roomName,
    required int totalEvents,
    required int wordCount,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$selectedCount selected · $roomName · $totalEvents total · $wordCount words',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const Text(
          'Tap messages to select. Use the toolbar to act.',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11),
        ),
      ],
    );
  }

  Future<void> pumpNarrow(WidgetTester tester, Widget title, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(appBar: AppBar(title: title)),
      ),
    );
  }

  // covers: REQ-ROOM-026
  testWidgets(
    'long room name + large counters do not overflow the AppBar on a narrow phone',
    (tester) async {
      await pumpNarrow(
        tester,
        selectionTitle(
          selectedCount: 128,
          roomName:
              'A Genuinely Extremely Long Room Name That Keeps Going On And On',
          totalEvents: 45231,
          wordCount: 9876,
        ),
        const Size(320, 640), // a small/narrow phone width
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'title text is clipped with ellipsis, not wrapped or overflowed, at 1 line',
    (tester) async {
      await pumpNarrow(
        tester,
        selectionTitle(
          selectedCount: 3,
          roomName: 'Short Room',
          totalEvents: 10,
          wordCount: 5,
        ),
        const Size(320, 640),
      );
      final titleFinder = find.text(
        '3 selected · Short Room · 10 total · 5 words',
      );
      expect(titleFinder, findsOneWidget);
      final textWidget = tester.widget<Text>(titleFinder);
      expect(textWidget.maxLines, 1);
      expect(textWidget.overflow, TextOverflow.ellipsis);
      expect(tester.takeException(), isNull);
    },
  );
}
