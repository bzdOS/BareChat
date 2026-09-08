// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-042 (requirements/map/spaces_rooms.xml,
// requirements/audit/spaces_rooms.xml, hub REDACTED-49): "the app never shows
// 'Empty Room' for a room that is not empty."
//
// Root cause lives entirely on the Rust side: native/barechat_core/src/
// lib.rs's `room_to_json` (~:1017-1032) falls back to matrix-sdk-base's
// `Room::cached_display_name()`, which resolves to
// `compute_display_name_from_heroes` (matrix-sdk-base-0.18.0/src/room/
// display_name.rs:497-524) — it returns `RoomDisplayName::Empty` ("Empty
// Room") whenever its OWN cached `num_joined_invited` count reads <=1. The
// audit's own gap explicitly says the exact trigger (why that count reads
// stale/wrong for a room that demonstrably has several real members) is not
// isolated, and this phase's brief is explicit: don't chase that race — pin
// the APP-SIDE behaviour instead. Concretely: BareChat's own [BCRoom] model
// already carries [BCRoom.memberCount] (populated from the same room_to_json
// payload, independently of the `name` field's own possibly-stale value —
// see models.dart's `memberCount` field and its `fromJson`'s
// `member_count`). Today, neither of BareChat's two places that render a
// room's fallback name (the chat-list row — chat_list_item.dart:74,
// `room.name ?? room.id` — and a room notification's title/summary line —
// sync_usecase.dart:740, `room.name ?? room.id`, and :847's
// `groupSummaryLines`) ever cross-checks that name against `memberCount`
// before showing it. So whatever string the backend handed over as `name`
// (correct or, per this defect, a stale "Empty Room") is shown verbatim
// even when the SAME payload's own `memberCount` says otherwise. Both
// tests below hand the app exactly the shape the real defect produces (a
// `BCRoom` whose `name` is "Empty Room" and whose `memberCount` is > 1 —
// the observed, real, self-contradictory payload) and assert on the
// requirement's own words: that combination must never render as "Empty
// Room" in either surface. No live homeserver, no matrix-sdk cache race
// involved — this only requires the fix to stop trusting `name` blindly
// once `memberCount` contradicts it.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-ROOM-042
  group('REQ-ROOM-042: a room with real membership must not display as '
      '"Empty Room"', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init();
    });

    testWidgets(
      'chat-list row: name "Empty Room" + memberCount 5 does not render '
      '"Empty Room"',
      (tester) async {
        final room = BCRoom(
          '!busy:server.org',
          name: 'Empty Room',
          memberCount: 5,
          hasNewMessages: true,
        );
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: BCChatListItem(room: room, onTap: () {}),
            ),
          ),
        );
        // pumpAndSettle, not a bare pump(): L10n uses deferred loading (see
        // chat_list_item_test.dart's own doc comment on the same point).
        await tester.pumpAndSettle();

        expect(
          find.text('Empty Room'),
          findsNothing,
          reason:
              'REQ-ROOM-042: a room BareChat itself knows has 5 members '
              '(BCRoom.memberCount) must not render the empty-room '
              'placeholder just because the backend-supplied name string '
              'happens to say so',
        );
      },
    );

    test('room notification: name "Empty Room" + memberCount 5 does not '
        'appear as "Empty Room" in the notification summary line', () async {
      final useCase = SyncUseCase(_FakeBackend());
      final room = BCRoom(
        '!busy:server.org',
        name: 'Empty Room',
        memberCount: 5,
        isDirectChat: false,
      );
      // groupSummaryLines (sync_usecase.dart:836-848) reads the room's
      // name from the merged store, same as a real poll would populate
      // it via `store.merge(result.rooms)` in `_poll()`.
      useCase.store.merge([room]);
      final ev = BCEvent(
        'e1',
        senderId: '@alice:server.org',
        senderName: 'Alice',
        body: 'anyone around?',
        eventType: 'm.room.message',
      );
      await useCase.debugShowRoomNotification(room, ev);

      final lines = useCase.groupSummaryLines;
      expect(lines, hasLength(1));
      expect(
        lines.single,
        isNot(startsWith('Empty Room:')),
        reason:
            'REQ-ROOM-042: the notification summary line for a room '
            'BareChat itself knows has 5 members must not read "Empty '
            'Room: ..." just because the backend-supplied name string '
            'happens to say so',
      );
    });
  });
}
