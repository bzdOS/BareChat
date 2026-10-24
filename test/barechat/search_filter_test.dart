// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter_test/flutter_test.dart';

BCEvent msg(
  String id, {
  String? body,
  String? sender,
  String? eventType,
  String? msgType,
  bool hasMessageType = true,
  Map<String, dynamic>? content,
}) => BCEvent(
  id,
  senderId: sender ?? '@alice:example.org',
  body: body,
  messageType: hasMessageType ? (msgType ?? 'm.text') : null,
  eventType: eventType ?? 'm.room.message',
  content: content,
);

/// An `m.replace` edit event targeting [originalId], as sent by
/// ChatController.sendEdit's real Matrix content shape.
BCEvent edit(
  String id, {
  required String originalId,
  required String body,
  String? sender,
}) => msg(
  id,
  sender: sender,
  body: body,
  content: {
    'm.relates_to': {'rel_type': 'm.replace', 'event_id': originalId},
    'm.new_content': {'msgtype': 'm.text', 'body': body},
  },
);

void main() {
  // covers: REQ-FIND-001
  test('body search matches text messages only', () {
    final events = [
      msg('1', body: 'hello world'),
      msg('2', body: 'goodbye', eventType: 'm.file', msgType: 'm.file'),
    ];
    final results = filterSearchResults(events, 'hello');
    expect(results.map((e) => e.id), ['1']);
  });

  test('state events (e.g. member/topic changes) never match', () {
    final events = [
      msg('1', body: 'hello world'),
      msg(
        '2',
        eventType: 'm.room.member',
        body: null,
        msgType: null,
        hasMessageType: false,
      ),
      msg(
        '3',
        eventType: 'm.room.topic',
        body: 'hello there',
        msgType: null,
        hasMessageType: false,
      ),
    ];
    final results = filterSearchResults(events, 'hello');
    expect(results.map((e) => e.id), ['1']);
  });

  test('reactions never match, even by sender id', () {
    final events = [
      msg(
        '1',
        sender: '@bob:example.org',
        eventType: 'm.reaction',
        msgType: 'm.reaction',
      ),
      msg('2', sender: '@bob:example.org', body: 'hi bob'),
    ];
    final results = filterSearchResults(events, 'bob');
    expect(results.map((e) => e.id), ['2']);
  });

  test('sender search matches only real messages', () {
    final events = [
      msg('1', sender: '@carol:example.org', body: 'anything'),
      msg(
        '2',
        sender: '@carol:example.org',
        eventType: 'm.room.avatar',
        body: null,
        msgType: null,
        hasMessageType: false,
      ),
    ];
    final results = filterSearchResults(events, 'carol');
    expect(results.map((e) => e.id), ['1']);
  });

  // covers: REQ-FIND-006
  group('REQ-FIND-006 (#2524): pre-edit messages do not show in search', () {
    test('the stale original body is excluded once an edit event exists', () {
      final events = [
        msg('orig', body: 'the meating is at noon'),
        edit('edit1', originalId: 'orig', body: 'the meeting is at noon'),
      ];
      // Old bug: 'meating' (a typo only the pre-edit body has) would still
      // surface a stale search hit for the original event.
      final staleHit = filterSearchResults(events, 'meating');
      expect(
        staleHit,
        isEmpty,
        reason:
            'the superseded original must never match, even on its own now-stale text',
      );

      // The corrected text (only present via the edit event) must match.
      final freshHit = filterSearchResults(events, 'meeting');
      expect(freshHit.map((e) => e.id), ['edit1']);
    });

    test(
      'an event with no edit still matches normally (no false exclusion)',
      () {
        final events = [
          msg('1', body: 'hello world'),
          edit('edit1', originalId: 'someone-else', body: 'unrelated edit'),
        ];
        final results = filterSearchResults(events, 'hello');
        expect(results.map((e) => e.id), ['1']);
      },
    );

    test(
      'a message edited twice: only the final edit event remains searchable',
      () {
        final events = [
          msg('orig', body: 'v1 text'),
          edit('edit1', originalId: 'orig', body: 'v2 text'),
          edit('edit2', originalId: 'edit1', body: 'v3 text final'),
        ];
        expect(filterSearchResults(events, 'v1'), isEmpty);
        expect(filterSearchResults(events, 'v2'), isEmpty);
        final results = filterSearchResults(events, 'final');
        expect(results.map((e) => e.id), ['edit2']);
      },
    );

    test('supersededByEdit collects every edited-away original id', () {
      final events = [
        msg('a', body: 'a'),
        msg('b', body: 'b'),
        edit('e1', originalId: 'a', body: 'a2'),
        edit('e2', originalId: 'b', body: 'b2'),
      ];
      expect(supersededByEdit(events), {'a', 'b'});
    });
  });

  group('REQ-FIND-005 (#57): searchTabAction', () {
    test('a non-Tab key is always ignored, even with matches', () {
      expect(
        searchTabAction(
          isTabKeyDown: false,
          hasMatches: true,
          shiftPressed: false,
        ),
        SearchTabAction.ignore,
      );
    });

    test(
      'Tab with no matches is ignored (lets normal focus traversal happen)',
      () {
        expect(
          searchTabAction(
            isTabKeyDown: true,
            hasMatches: false,
            shiftPressed: false,
          ),
          SearchTabAction.ignore,
        );
      },
    );

    test('plain Tab with matches jumps to the next match', () {
      expect(
        searchTabAction(
          isTabKeyDown: true,
          hasMatches: true,
          shiftPressed: false,
        ),
        SearchTabAction.next,
      );
    });

    test('Shift+Tab with matches jumps to the previous match', () {
      expect(
        searchTabAction(
          isTabKeyDown: true,
          hasMatches: true,
          shiftPressed: true,
        ),
        SearchTabAction.previous,
      );
    });

    test('Shift+Tab with no matches is still ignored, not previous', () {
      expect(
        searchTabAction(
          isTabKeyDown: true,
          hasMatches: false,
          shiftPressed: true,
        ),
        SearchTabAction.ignore,
      );
    });
  });

  // REQ-FIND-009 (#576/#2787's "archive" half) / REQ-ROOM-030: `filterByArchived`
  // is the pure predicate chat_list.dart's `_filteredRooms` getter uses so
  // every filter except the dedicated "Archived" chip hides archived rooms
  // (the whole point of archiving one), while the "Archived" chip shows only
  // them. It never reorders — chat_list.dart's own recency comparator runs
  // on whatever this returns, which is what makes the second group below
  // ("a message in an archived room...") actually happen.
  // covers: REQ-FIND-009
  group('filterByArchived (REQ-FIND-009)', () {
    test('showArchived: false keeps only non-archived rooms', () {
      final rooms = [
        BCRoom.fromJson({'id': '!a', 'is_archived': true}),
        BCRoom.fromJson({'id': '!b', 'is_archived': false}),
        BCRoom.fromJson({'id': '!c'}), // absent -> defaults to false
      ];
      expect(filterByArchived(rooms, showArchived: false).map((r) => r.id), [
        '!b',
        '!c',
      ]);
    });

    test('showArchived: true keeps only archived rooms', () {
      final rooms = [
        BCRoom.fromJson({'id': '!a', 'is_archived': true}),
        BCRoom.fromJson({'id': '!b', 'is_archived': false}),
      ];
      expect(filterByArchived(rooms, showArchived: true).map((r) => r.id), [
        '!a',
      ]);
    });

    test(
      'no archived rooms at all: showArchived:true is simply empty, not an error',
      () {
        final rooms = [
          BCRoom.fromJson({'id': '!a'}),
          BCRoom.fromJson({'id': '!b'}),
        ];
        expect(filterByArchived(rooms, showArchived: true), isEmpty);
      },
    );

    test('empty room list in, empty list out for either flag', () {
      expect(filterByArchived(const [], showArchived: true), isEmpty);
      expect(filterByArchived(const [], showArchived: false), isEmpty);
    });
  });

  // REQ-ROOM-030's specific clause: "Receive message in archived room;
  // verify it appears at top of list." Once "archived" is a real per-room
  // flag (this wave's fix), that "list" is the Archived-filtered view —
  // there is deliberately no separate auto-unarchive-on-new-message rule
  // (matching how `m.lowpriority` rooms already don't un-lowprioritize
  // themselves on new activity either): a new message just bumps
  // latest_event_time through the normal sync/merge path, and the shared
  // most-recent-first comparator (already covered for the non-archived case
  // by RoomStore.rooms' own sort, see room_store.dart) does the rest.
  // covers: REQ-ROOM-030
  group(
    'a message in an archived room sorts it to the top of the archived view (REQ-ROOM-030)',
    () {
      test(
        'RoomStore.rooms + filterByArchived already orders archived rooms by recency',
        () {
          final store = RoomStore();
          store.merge([
            BCRoom.fromJson({
              'id': '!old',
              'is_archived': true,
              'latest_event_time': 100,
            }),
            BCRoom.fromJson({
              'id': '!new',
              'is_archived': true,
              'latest_event_time': 200,
            }),
            BCRoom.fromJson({
              'id': '!not-archived',
              'is_archived': false,
              'latest_event_time': 999,
            }),
          ]);
          final archivedView = filterByArchived(
            store.rooms,
            showArchived: true,
          );
          expect(archivedView.map((r) => r.id), ['!new', '!old']);
        },
      );

      test(
        'a fresh incremental sync batch (a "received message") re-sorts an archived room to the top',
        () {
          final store = RoomStore();
          store.merge([
            BCRoom.fromJson({
              'id': '!a',
              'is_archived': true,
              'latest_event_time': 100,
            }),
            BCRoom.fromJson({
              'id': '!b',
              'is_archived': true,
              'latest_event_time': 200,
            }),
          ]);
          expect(
            filterByArchived(store.rooms, showArchived: true).map((r) => r.id),
            ['!b', '!a'],
          );

          // '!a' (currently last) receives a new message — a real incremental
          // sync batch only carries the room(s) that actually changed, exactly
          // like RoomStore.merge's own doc comment describes.
          store.merge([
            BCRoom.fromJson({
              'id': '!a',
              'is_archived': true,
              'latest_event_time': 300,
            }),
          ]);

          expect(
            filterByArchived(store.rooms, showArchived: true).map((r) => r.id),
            ['!a', '!b'],
            reason:
                'the room that just got a new message must now sort first within the archived view',
          );
        },
      );

      test(
        'the room stays archived after the new message (no auto-unarchive)',
        () {
          final store = RoomStore();
          store.merge([
            BCRoom.fromJson({
              'id': '!a',
              'is_archived': true,
              'latest_event_time': 100,
            }),
          ]);
          store.merge([
            BCRoom.fromJson({
              'id': '!a',
              'is_archived': true,
              'latest_event_time': 200,
            }),
          ]);
          expect(store.byId('!a')!.isArchived, isTrue);
        },
      );
    },
  );
}
