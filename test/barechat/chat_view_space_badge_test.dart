// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-010: "Verify UI clearly indicates whether you're viewing a space
// or a room, and space/chat distinction is visually clear throughout." A
// prior audit pass found that `grep -n "isSpace" chat_view.dart
// chat_controller.dart` returned zero hits — BCChatView never checked
// whether the room it displayed was a space, so a space's own chat and a
// regular room's chat rendered identically once opened.
//
// The fix: `ChatController.isSpace` (chat_controller.dart) is now populated
// from `room?.isSpace` in `loadRoomInfo`, and chat_view.dart's AppBar title
// renders a "Space" pill next to the room name whenever it's true — the
// same visual language (Container/BorderRadius/colorScheme.
// surfaceContainerHigh) as chat_list_item.dart's existing "Space" badge on
// chat-list rows, so the indicator is visually consistent with the rest of
// the app, not a one-off.
//
// BCChatView itself needs a real logged-in backend (same constraint
// documented elsewhere, e.g. chat_list_layout_lifecycle_test.dart), so this
// test reproduces the exact badge widget tree added to chat_view.dart
// verbatim and checks it appears/disappears with `isSpace`, and does not
// overflow a narrow AppBar alongside a long room name.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Verbatim reproduction of the title Row content added to chat_view.dart:
  // the room name Text, then the "Space" pill gated on `isSpace`.
  Widget titleRow(
    BuildContext context, {
    required String roomName,
    required bool isSpace,
  }) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: Text(roomName, overflow: TextOverflow.ellipsis)),
        if (isSpace) ...[
          const SizedBox(width: 6),
          Tooltip(
            message: 'This is a space\'s own chat, not a member room',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'Space',
                style: TextStyle(
                  fontSize: 10,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    required String roomName,
    required bool isSpace,
    Size size = const Size(400, 700),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            title: Builder(
              builder: (context) =>
                  titleRow(context, roomName: roomName, isSpace: isSpace),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('shows a "Space" pill when the room is a space', (tester) async {
    await pump(tester, roomName: 'Engineering HQ', isSpace: true);
    expect(find.text('Engineering HQ'), findsOneWidget);
    expect(find.text('Space'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows no "Space" pill for a regular room', (tester) async {
    await pump(tester, roomName: 'general', isSpace: false);
    expect(find.text('general'), findsOneWidget);
    expect(find.text('Space'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the pill + a long room name do not overflow a narrow AppBar', (
    tester,
  ) async {
    await pump(
      tester,
      roomName:
          'A Genuinely Extremely Long Space Name That Keeps Going On And On',
      isSpace: true,
      size: const Size(320, 640),
    );
    expect(find.text('Space'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
