// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-MISC-024: cold-start offline room list recovery.
///
/// Before the fix, [SyncUseCase] populated [RoomStore] exclusively from
/// sync-poll results. After a process kill, the chat list stayed empty
/// until a sync round trip completed — even though every joined room was
/// already on disk (matrix-rust-sdk's persisted state store).
///
/// The fix: [SyncUseCase._seedRoomsFromLocalStore] calls
/// [MatrixBackend.getRooms] (which reads `client.joined_rooms()` from
/// the persisted store — no network needed) and adds the result to the
/// [RoomStore]. This file tests the properties the fix relies on:
///
///   1. RoomStore.merge with an empty store populates it from backend data.
///   2. A later sync result wins over the seed (seed is strictly weaker).
///   3. A seed that lands after a sync batch (the read runs off the UI
///      isolate) adds the rooms the batch did not list, and never
///      overwrites or resurrects a room.
///
/// These are hermetic pure-function tests — no live .so or network needed.
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// Minimal BCRoom factory for test purposes.
BCRoom _room(
  String id, {
  BCMembership membership = BCMembership.join,
  int time = 1735689600000,
}) {
  return BCRoom(
    id,
    name: 'Room $id',
    membership: membership,
    latestEventTime: time,
  );
}

void main() {
  group('REQ-MISC-024: cold-start offline room list recovery', () {
    test('empty RoomStore is populated by merge with backend rooms', () {
      final store = RoomStore();
      expect(store.isEmpty, isTrue);

      final rooms = [_room('!a:hs'), _room('!b:hs'), _room('!c:hs')];
      store.merge(rooms);

      expect(store.isEmpty, isFalse);
      expect(store.length, 3);
      expect(
        store.rooms.map((r) => r.id).toSet(),
        containsAll(['!a:hs', '!b:hs', '!c:hs']),
      );
    });

    test('sync result arriving after seed overwrites seed data', () {
      final store = RoomStore();

      // Simulate seed: getRooms returns 2 rooms from local store.
      store.merge([_room('!a:hs'), _room('!b:hs')]);
      expect(store.length, 2);

      // Simulate first real sync: only !a:hs is in the batch, !b:hs is
      // absent (the batch only lists rooms that changed). merge keeps
      // !b:hs from the seed and refreshes !a:hs from the sync.
      final syncBatch = [
        BCRoom(
          '!a:hs',
          name: 'Updated A',
          membership: BCMembership.join,
          latestEventTime: 1735776000000,
        ),
      ];
      store.merge(syncBatch);

      // Both rooms still present — the seed room was NOT dropped just
      // because it was absent from the sync batch (REQ-MISC-017
      // reconciliation hasn't kicked in yet).
      expect(store.length, 2);
      final a = store.byId('!a:hs');
      expect(a?.name, 'Updated A');
    });

    test('a seed that lands after a sync batch adds the missing rooms only', () {
      final store = RoomStore();

      // The first sync batch lists just the rooms that changed...
      store.merge([
        BCRoom(
          '!a:hs',
          name: 'Fresh A',
          membership: BCMembership.join,
          latestEventTime: 1735776000000,
        ),
      ]);

      // ...and the seed read (off the UI isolate, so it can finish later)
      // brings every joined room, with an older copy of !a:hs.
      final added = store.addMissing([
        _room('!a:hs'),
        _room('!b:hs'),
        _room('!c:hs'),
      ]);

      expect(added, 2);
      expect(store.length, 3);
      // The sync data for !a:hs is not overwritten by the older seed copy.
      expect(store.byId('!a:hs')?.name, 'Fresh A');
      expect(store.byId('!b:hs'), isNotNull);
      // Seeding the same list again adds nothing.
      expect(store.addMissing([_room('!b:hs')]), 0);
    });

    test('a seed does not bring back a room the store dropped as left', () {
      final store = RoomStore();
      store.merge([
        _room('!stay:hs'),
        _room('!gone:hs', membership: BCMembership.leave),
      ]);
      // The next batch does not mention !gone:hs: the leave is confirmed.
      store.merge([_room('!stay:hs')]);
      expect(store.byId('!gone:hs'), isNull);

      // A stale seed read still lists it as joined.
      final added = store.addMissing([_room('!stay:hs'), _room('!gone:hs')]);

      expect(added, 0);
      expect(store.byId('!gone:hs'), isNull);

      // After clear() (account switch) nothing is remembered.
      store.clear();
      expect(store.addMissing([_room('!gone:hs')]), 1);
    });

    test(
      'seed rooms with leave membership are tracked for deferred removal',
      () {
        final store = RoomStore();
        final batch = [
          _room('!joined:hs'),
          _room('!left:hs', membership: BCMembership.leave),
        ];
        store.merge(batch);

        expect(store.length, 2);
        final left = store.byId('!left:hs');
        expect(left?.membership, BCMembership.leave);

        // A second batch that does NOT mention !left:hs confirms the leave
        // (REQ-MISC-017 reconciliation).
        store.merge([_room('!joined:hs')]);

        // !left:hs should now be removed.
        expect(store.length, 1);
        expect(store.byId('!left:hs'), isNull);
      },
    );
  });
}
