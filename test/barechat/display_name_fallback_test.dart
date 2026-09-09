// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-ROOM-042 / REDACTED-162: verify BCRoom.displayName fallback chain:
///   canonical alias → room_id → current default
///
/// Rooms without m.room.name get "Empty Room" from the backend. This test
/// ensures displayName NEVER returns "Empty Room" for a room with >1 member,
/// falling through to canonical alias or room_id instead.

import 'package:barechat/barechat/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

BCRoom _room({
  String? name,
  String? canonicalAlias,
  int memberCount = 2,
  String id = '!test:localhost',
}) {
  return BCRoom(
    id,
    name: name,
    canonicalAlias: canonicalAlias,
    memberCount: memberCount,
  );
}

void main() {
  group('REQ-ROOM-042 / REDACTED-162: displayName fallback chain', () {
    test('returns name when it is a real (non-Empty-Room) name', () {
      final room = _room(name: 'My Room');
      expect(room.displayName, 'My Room');
    });

    test('returns canonical alias when name is Empty Room and members > 1', () {
      final room = _room(
        name: 'Empty Room',
        canonicalAlias: '#general:localhost',
        memberCount: 5,
      );
      expect(room.displayName, '#general:localhost');
    });

    test('returns room id when name is Empty Room and no canonical alias', () {
      final room = _room(
        name: 'Empty Room',
        memberCount: 3,
      );
      expect(room.displayName, '!test:localhost');
    });

    test('returns Empty Room for solo rooms (memberCount <= 1)', () {
      final room = _room(
        name: 'Empty Room',
        memberCount: 1,
      );
      expect(room.displayName, 'Empty Room');
    });

    test('returns room id when name is null and no canonical alias', () {
      final room = _room(name: null);
      expect(room.displayName, '!test:localhost');
    });

    test('returns canonical alias when name is null', () {
      final room = _room(
        name: null,
        canonicalAlias: '#chat:localhost',
      );
      expect(room.displayName, '#chat:localhost');
    });

    test('NEVER shows Empty Room for multi-member rooms regardless of alias', () {
      // Stress the chain: Empty Room + 10 members + no alias = room id
      final room = _room(
        name: 'Empty Room',
        memberCount: 10,
      );
      expect(room.displayName, isNot('Empty Room'));
      expect(room.displayName, '!test:localhost');
    });

    test('canonical alias takes priority over room id', () {
      final room = _room(
        name: 'Empty Room',
        canonicalAlias: '#priority:localhost',
        id: '!fallback:localhost',
        memberCount: 2,
      );
      expect(room.displayName, '#priority:localhost');
    });
  });
}
