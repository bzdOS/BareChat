// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// Test for room preview (chat list tile): must show the latest message from
// the sync timeline's `latest_event`, not an empty placeholder.
//
// A fake /sync response carries timeline events (tl=3, tl=1) for a room.
// Opening the room renders 3 messages. But the chat-list preview showed
// "Say hi! No messages yet" for ALL rooms, because latest_event was stale
// (read from matrix-sdk's room.latest_event() cache rather than the sync
// timeline delta).
//
// This test verifies that a BCRoom constructed from a sync JSON payload
// with a populated `latest_event` field renders its body in BCChatListItem's
// preview text, not the empty-state placeholder.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  Future<void> pumpItem(WidgetTester tester, BCRoom room) {
    return tester.pumpWidget(
      MaterialApp(
        // Explicit locale: the placeholder is localized, so the expected
        // text must come from L10n for this locale, not a literal.
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(
            key: ValueKey(room.id),
            room: room,
            onTap: () {},
          ),
        ),
      ),
    );
  }

  testWidgets('BCChatListItem shows latest_event body from sync timeline, '
      'not the "no messages yet" placeholder', (tester) async {
    // Simulates a room whose latest_event was populated from a real sync
    // timeline delta (e.g. "Hello from sync timeline").
    final room = BCRoom.fromJson({
      'id': '!with-latest:localhost',
      'name': 'Sync Room',
      'membership': 'join',
      'latest_event': {
        'id': '\$latest:localhost',
        'sender_id': '@bob:localhost',
        'body': 'Hello from sync timeline',
        'event_type': 'm.room.message',
        'message_type': 'm.text',
        'origin_server_ts': 1700000001000,
      },
      'latest_event_time': 1700000001000,
      'member_count': 3,
    });

    await pumpItem(tester, room);
    await tester.pumpAndSettle();

    expect(find.text('bob: Hello from sync timeline'), findsOneWidget);
    final l10n = L10n.of(tester.element(find.byType(BCChatListItem)));
    expect(find.text(l10n.noMessagesYet), findsNothing);
  });

  testWidgets(
    'BCChatListItem shows placeholder only when latest_event is genuinely absent',
    (tester) async {
      // A brand-new room with no events yet: latest_event is null/missing.
      final room = BCRoom.fromJson({
        'id': '!empty:localhost',
        'name': 'Empty Room',
        'membership': 'join',
        'member_count': 0,
      });

      await pumpItem(tester, room);
      await tester.pumpAndSettle();

      final l10n = L10n.of(tester.element(find.byType(BCChatListItem)));
      expect(find.text(l10n.noMessagesYet), findsOneWidget);
      expect(room.latestEvent, isNull);
    },
  );
}
