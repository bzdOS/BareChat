// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-E2EE-010: pure-function tests for the self-destruct/disappearing
// message convention on BCEvent (BCEvent.selfDestructContentKey,
// selfDestructAt, isSelfDestructExpiredAt). No real clock, no backend, no
// widget pump needed — [isSelfDestructExpiredAt] takes "now" as a parameter
// specifically so this is testable without one.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  BCEvent event(Map<String, dynamic>? content) => BCEvent(
    'm1',
    senderId: '@alice:example.org',
    body: 'hi',
    messageType: 'm.text',
    eventType: 'm.room.message',
    content: content,
    originServerTs: DateTime(2026, 1, 1).millisecondsSinceEpoch,
  );

  group('BCEvent.selfDestructAt', () {
    test('null when the event has no content at all', () {
      expect(event(null).selfDestructAt, isNull);
    });

    test('null when content has no self-destruct field', () {
      expect(event({'body': 'hi', 'msgtype': 'm.text'}).selfDestructAt, isNull);
    });

    test('null when the self-destruct field is malformed (not a map)', () {
      expect(
        event({BCEvent.selfDestructContentKey: 'not a map'}).selfDestructAt,
        isNull,
      );
    });

    test('null when expires_at is missing or not a number', () {
      expect(
        event({
          BCEvent.selfDestructContentKey: <String, dynamic>{},
        }).selfDestructAt,
        isNull,
      );
      expect(
        event({
          BCEvent.selfDestructContentKey: {'expires_at': 'soon'},
        }).selfDestructAt,
        isNull,
      );
    });

    test('parses a well-formed expiry into a DateTime', () {
      final expiry = DateTime(2026, 6, 1, 12, 30);
      final e = event({
        BCEvent.selfDestructContentKey: {
          'expires_at': expiry.millisecondsSinceEpoch,
        },
      });
      expect(e.selfDestructAt, expiry);
    });
  });

  group('BCEvent.isSelfDestructExpiredAt', () {
    test('always false for a message with no timer', () {
      expect(event(null).isSelfDestructExpiredAt(DateTime(2099)), isFalse);
    });

    test('false before the expiry time', () {
      final expiry = DateTime(2026, 6, 1, 12, 0);
      final e = event({
        BCEvent.selfDestructContentKey: {
          'expires_at': expiry.millisecondsSinceEpoch,
        },
      });
      expect(
        e.isSelfDestructExpiredAt(expiry.subtract(const Duration(seconds: 1))),
        isFalse,
      );
    });

    test('true exactly at the expiry time (inclusive)', () {
      final expiry = DateTime(2026, 6, 1, 12, 0);
      final e = event({
        BCEvent.selfDestructContentKey: {
          'expires_at': expiry.millisecondsSinceEpoch,
        },
      });
      expect(e.isSelfDestructExpiredAt(expiry), isTrue);
    });

    test('true after the expiry time', () {
      final expiry = DateTime(2026, 6, 1, 12, 0);
      final e = event({
        BCEvent.selfDestructContentKey: {
          'expires_at': expiry.millisecondsSinceEpoch,
        },
      });
      expect(
        e.isSelfDestructExpiredAt(expiry.add(const Duration(days: 1))),
        isTrue,
      );
    });
  });

  // REQ-ROOM-029: `isLowPriority` was changed from a `final` field to a
  // mutable one so AppState.setLowPriority can apply an optimistic local
  // update (the same pattern already used for isFavourite/isMuted) the
  // instant the new "Mark as low priority" room-menu entry is tapped,
  // ahead of the next sync round-trip confirming the server-side tag.
  // covers: REQ-ROOM-029
  group('BCRoom.isLowPriority (REQ-ROOM-029)', () {
    test('fromJson parses is_low_priority true', () {
      final room = BCRoom.fromJson({
        'id': '!r:server.org',
        'is_low_priority': true,
      });
      expect(room.isLowPriority, isTrue);
    });

    test('defaults to false when absent from the JSON', () {
      final room = BCRoom.fromJson({'id': '!r:server.org'});
      expect(room.isLowPriority, isFalse);
    });

    test(
      'is mutable in place (regression guard: must not become final again)',
      () {
        final room = BCRoom.fromJson({
          'id': '!r:server.org',
          'is_low_priority': false,
        });
        expect(room.isLowPriority, isFalse);
        room.isLowPriority = true;
        expect(room.isLowPriority, isTrue);
      },
    );

    test(
      'RoomStore.merge carries a later sync batch\'s is_low_priority through',
      () {
        final store = RoomStore();
        store.merge([
          BCRoom.fromJson({'id': '!r:server.org', 'is_low_priority': false}),
        ]);
        expect(store.byId('!r:server.org')!.isLowPriority, isFalse);
        store.merge([
          BCRoom.fromJson({'id': '!r:server.org', 'is_low_priority': true}),
        ]);
        expect(store.byId('!r:server.org')!.isLowPriority, isTrue);
      },
    );
  });

  // REQ-ROOM-030/REQ-FIND-009: `isArchived` follows the exact same round
  // trip as `isLowPriority` above (mutable field, populated from
  // `is_archived` in the sync JSON, carried through RoomStore.merge) — this
  // app's own custom `im.barechat.archived` tag, since Matrix has no
  // standard "archived room" concept. See AppState.setArchived
  // (app_state.dart) and barechat_set_room_archived
  // (native/barechat_core/src/lib.rs) for the rest of the round trip this
  // model layer sits on top of.
  group('BCRoom.isArchived (REQ-ROOM-030/REQ-FIND-009)', () {
    test('fromJson parses is_archived true', () {
      final room = BCRoom.fromJson({
        'id': '!r:server.org',
        'is_archived': true,
      });
      expect(room.isArchived, isTrue);
    });

    test('defaults to false when absent from the JSON', () {
      final room = BCRoom.fromJson({'id': '!r:server.org'});
      expect(room.isArchived, isFalse);
    });

    test(
      'is mutable in place (regression guard: must not become final again)',
      () {
        final room = BCRoom.fromJson({
          'id': '!r:server.org',
          'is_archived': false,
        });
        expect(room.isArchived, isFalse);
        room.isArchived = true;
        expect(room.isArchived, isTrue);
      },
    );

    test(
      'RoomStore.merge carries a later sync batch\'s is_archived through',
      () {
        final store = RoomStore();
        store.merge([
          BCRoom.fromJson({'id': '!r:server.org', 'is_archived': false}),
        ]);
        expect(store.byId('!r:server.org')!.isArchived, isFalse);
        store.merge([
          BCRoom.fromJson({'id': '!r:server.org', 'is_archived': true}),
        ]);
        expect(store.byId('!r:server.org')!.isArchived, isTrue);
      },
    );
  });
}
