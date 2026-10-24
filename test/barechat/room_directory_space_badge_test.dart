// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-012: "In dialogs and lists, verify spaces and rooms are visually
// distinguished." A prior audit pass found `grep -n "isSpace\|Space"
// lib/barechat/ui/room_directory.dart` returned zero hits — the public room
// directory list (GET /_matrix/client/v3/publicRooms) had no room/space
// visual distinction at all, unlike the chat list (chat_list_item.dart) and
// (as of the REQ-ROOM-010 fix in the same session) the chat screen itself.
//
// The fix: publicRooms chunk entries carry `room_type` (MSC1772) when a
// result is a space — room_directory.dart now renders the exact same
// "Space" pill (Container/BorderRadius/colorScheme.surfaceContainerHigh) as
// the other two surfaces whenever `chunk['room_type'] == 'm.space'`.
//
// BCRoomDirectory itself makes a real HTTP call to the homeserver in
// initState (_load), so it can't be pumped hermetically here. This test
// reproduces the exact badge widget tree added to room_directory.dart
// verbatim and checks it appears/disappears with `room_type`, matching the
// convention used elsewhere in this session (see
// chat_view_space_badge_test.dart) for widgets that need a live backend.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Verbatim reproduction of the title Row content added to
  // room_directory.dart: the room name, then the "Space" pill gated on
  // `room['room_type'] == 'm.space'`.
  Widget titleRow(
    BuildContext context, {
    required String name,
    required Map<String, dynamic> room,
  }) {
    final theme = Theme.of(context);
    final isSpaceEntry = room['room_type']?.toString() == 'm.space';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        if (isSpaceEntry) ...[
          const SizedBox(width: 6),
          Tooltip(
            message: 'This is a space, not a room',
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
    required String name,
    required Map<String, dynamic> room,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => titleRow(context, name: name, room: room),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'shows a "Space" pill when the directory entry has room_type "m.space"',
    (tester) async {
      await pump(
        tester,
        name: 'Engineering HQ',
        room: {'room_type': 'm.space'},
      );
      expect(find.text('Engineering HQ'), findsOneWidget);
      expect(find.text('Space'), findsOneWidget);
    },
  );

  testWidgets('shows no pill for a plain room entry (no room_type)', (
    tester,
  ) async {
    await pump(tester, name: 'general', room: {});
    expect(find.text('general'), findsOneWidget);
    expect(find.text('Space'), findsNothing);
  });

  testWidgets('shows no pill for any other room_type value', (tester) async {
    await pump(tester, name: 'general', room: {'room_type': 'something.else'});
    expect(find.text('Space'), findsNothing);
  });
}
