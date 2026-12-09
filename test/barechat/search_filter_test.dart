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

  // REQ-ROOM-030's specific clause: "Receive message in archived room;
  // verify it appears at top of list." The ordering and the archived view's
  // membership are a core rule (chat_list.rs, tests_chat_list.rs
  // archived_view_puts_the_room_with_the_newer_message_first). On the Dart
  // side we only prove that RoomStore keeps contents and fields on merge.
  // covers: REQ-ROOM-030
  group('archived rooms in the store (REQ-ROOM-030)', () {
    test('RoomStore keeps archived rooms and their fields after a merge', () {
      final store = RoomStore();
      store.merge([
        BCRoom.fromJson({'id': '!a', 'is_archived': true, 'latest_event_time': 100}),
        BCRoom.fromJson({'id': '!b', 'is_archived': true, 'latest_event_time': 200}),
      ]);
      store.merge([
        BCRoom.fromJson({'id': '!a', 'is_archived': true, 'latest_event_time': 300}),
      ]);
      expect(store.rooms.map((r) => r.id).toSet(), {'!a', '!b'});
      expect(store.byId('!a')!.latestEventTime, 300);
      expect(store.byId('!a')!.isArchived, isTrue);
    });
  });
}
