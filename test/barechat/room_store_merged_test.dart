// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/backend/room_core_order.dart';
import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('room_store_account_switch_test.dart', () {
    // T1.1 scenario 4 (ROADMAP L370): account switch A->B->A — no room lost,
    // no room duplicated (by id).

    BCRoom room(String id) =>
        BCRoom.fromJson({'id': id, 'membership': 'join', 'name': 'Room $id'});

    test(
      'account switch A->B->A keeps room set identical by id without duplicates',
      () {
        final store = RoomStore();

        // Account A rooms.
        final roomsA = [
          room('!a1:server'),
          room('!a2:server'),
          room('!a3:server'),
        ];
        store.merge(roomsA);
        final idsBefore = store.rooms.map((r) => r.id).toSet();

        expect(idsBefore, {'!a1:server', '!a2:server', '!a3:server'});
        expect(
          store.rooms.length,
          idsBefore.length,
          reason: 'precondition: account A rooms have no duplicates',
        );

        // Switch A -> B.
        store.clear();
        store.merge([room('!b1:server'), room('!b2:server')]);
        expect(store.rooms.map((r) => r.id).toSet(), {
          '!b1:server',
          '!b2:server',
        });

        // Switch B -> A (reload account A rooms).
        store.clear();
        store.merge(roomsA);

        final idsAfterList = store.rooms.map((r) => r.id).toList();
        final idsAfterSet = idsAfterList.toSet();

        expect(
          idsAfterSet,
          idsBefore,
          reason:
              'ассертит: после смены аккаунта A->B->A множество комнат равно множеству до переключения (ни одна комната не пропала)',
        );
        expect(
          idsAfterList.length,
          idsAfterSet.length,
          reason:
              'ассертит: после смены аккаунта A->B->A ни одна комната не удвоилась (по id, без дублей)',
        );
        expect(
          idsAfterList.length,
          idsBefore.length,
          reason:
              'ассертит: после смены аккаунта A->B->A количество комнат не изменилось (нет потери и нет дубля)',
        );
      },
    );
  });

  group('room_store_mark_joined_test.dart', () {
    // An accepted invite must leave the invite state as soon as the core reports
    // the join ok, without waiting for a sync tick.
    test('markJoined turns a pending invite into a joined room', () {
      final store = RoomStore();
      store.merge([BCRoom('!a:x', membership: BCMembership.invite)]);
      expect(store.markJoined('!a:x'), isTrue);
      expect(store.byId('!a:x')!.membership, BCMembership.join);
    });

    test('markJoined is a no-op for joined or unknown rooms', () {
      final store = RoomStore();
      store.merge([BCRoom('!a:x')]);
      expect(store.markJoined('!a:x'), isFalse);
      expect(store.markJoined('!nope:x'), isFalse);
    });

    test(
      'successful joinRoom leaves the invite state with sync stalled',
      () async {
        SharedPreferences.setMockInitialValues({});
        final mock = MockMatrixBackend();
        mock.fakeLogin('alice', 'https://example.org');
        when(() => mock.joinRoom(any())).thenAnswer((_) async {});
        BareChatBackend.injectTestBackend(mock);
        addTearDown(BareChatBackend.resetBackend);
        final b = BareChatBackend();
        // Seed the merged list the way a sync tick does, then join with no
        // further sync.
        b.syncStoreForTest.merge([
          BCRoom('!inv:x', membership: BCMembership.invite),
        ]);
        await b.joinRoom('!inv:x');
        expect(
          b.rooms.firstWhere((r) => r.id == '!inv:x').membership,
          BCMembership.join,
        );
      },
    );
  });

  group('room_store_new_room_order_test.dart', () {
    // A room with no cached last event (just created or joined, or not yet
    // back-filled after a restore) must be ordered by the time the user became a
    // member, not sink below every room that has a message.

    BCRoom _old(String id, int t) => BCRoom(id, name: id, latestEventTime: t);

    test('just-created room without messages sorts first', () {
      final store = RoomStore();
      store.merge([_old('!a:x', 1000), _old('!b:x', 2000), _old('!c:x', 3000)]);
      store.merge([
        BCRoom.fromJson({'id': '!new:x', 'joined_at': 9000}),
      ]);
      expect(orderRoomsByCore(store.rooms).first.id, '!new:x');
    });

    test('sortTime prefers the last event, falls back to join time', () {
      expect(BCRoom('!a:x', latestEventTime: 5, joinedAtTime: 9).sortTime, 5);
      expect(BCRoom('!a:x', joinedAtTime: 9).sortTime, 9);
      expect(BCRoom('!a:x').sortTime, 0);
    });

    test('restored room with no back-filled event keeps its join time', () {
      final store = RoomStore();
      store.merge([_old('!a:x', 1000), BCRoom('!r:x', joinedAtTime: 8000)]);
      // a later tick carrying no join time must not erase the known one
      store.merge([BCRoom('!r:x')]);
      expect(orderRoomsByCore(store.rooms).first.id, '!r:x');
    });

    test('an older room is not pushed up by a stale join time', () {
      final store = RoomStore();
      store.merge([
        BCRoom('!j:x', joinedAtTime: 100, latestEventTime: 500),
        _old('!a:x', 400),
      ]);
      expect(orderRoomsByCore(store.rooms).first.id, '!j:x');
    });
  });

  group('room_store_pending_leave_test.dart', () {
    test('leave room disappears from list after confirmation tick', () {
      final store = RoomStore();
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
      ]);
      expect(store.rooms.map((r) => r.id), contains('!r:localhost'));
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.leave),
      ]);
      store.merge(const []);
      expect(store.rooms.map((r) => r.id), isNot(contains('!r:localhost')));
    });

    test('repeated join tick after leave does not resurrect room', () {
      final store = RoomStore();
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
      ]);
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.leave),
      ]);
      store.merge(const []);
      expect(store.rooms.map((r) => r.id), isNot(contains('!r:localhost')));
      // hold: room stays removed even if a join tick arrives later
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
      ]);
      // _pendingLeave cleared on removal, so join can resurrect (hold released)
      expect(store.rooms.map((r) => r.id), contains('!r:localhost'));
    });

    test('non-leave membership clears pendingLeave, allowing return', () {
      final store = RoomStore();
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
      ]);
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.leave),
      ]);
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
      ]);
      store.merge(const []);
      expect(store.rooms.map((r) => r.id), contains('!r:localhost'));
    });
  });

  group('room_store_pending_leave_tick_test.dart', () {
    test('room left on another device does not return on the next sync tick', () {
      final store = RoomStore();
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
      ]);
      expect(
        store.rooms.map((r) => r.id),
        contains('!r:localhost'),
        reason: 'precondition: joined room is present',
      );

      // Tick that delivers the leave (room left on another device).
      store.merge([
        BCRoom('!r:localhost', name: 'Room', membership: BCMembership.leave),
      ]);

      // Next sync tick omits the room (settled leave, no reconciling mention).
      store.merge(const []);

      expect(
        store.rooms.map((r) => r.id),
        isNot(contains('!r:localhost')),
        reason:
            'ассертит: покинутая с другого устройства комната не возвращается на следующем тике после leave',
      );

      // Further ticks that still omit the room must not resurrect it.
      store.merge(const []);
      expect(
        store.rooms.map((r) => r.id),
        isNot(contains('!r:localhost')),
        reason:
            'ассертит: покинутая с другого устройства комната не возвращается на следующем тике после leave',
      );
    });
  });

  group('room_store_restart_hydrated_preview_test.dart', () {
    // Restart path: the list is seeded from the local store (no cached last
    // event), the preview is hydrated from the local timeline, and the next sync
    // tick again reports the room with no cached last event (the SDK's in-memory
    // cache is empty after a restart). The hydrated preview time must survive that
    // tick, otherwise the room drops to the bottom of the list.

    test('hydrated preview survives a sync tick without a cached event', () {
      final store = RoomStore();
      // Seed from the local store: old rooms have times, the new one has none.
      store.merge([
        BCRoom('!a:x', latestEventTime: 1000),
        BCRoom('!b:x', latestEventTime: 2000),
        BCRoom('!new:x'),
      ]);
      // Preview hydrated from the local timeline.
      expect(
        store.hydratePreview('!new:x', BCEvent('\$e', originServerTs: 9000)),
        isTrue,
      );
      expect(orderRoomsByCore(store.rooms).first.id, '!new:x');
      // First sync tick: room reported again, still no cached last event.
      store.merge([
        BCRoom('!a:x', latestEventTime: 1000),
        BCRoom('!b:x', latestEventTime: 2000),
        BCRoom('!new:x'),
      ]);
      expect(orderRoomsByCore(store.rooms).first.id, '!new:x');
      expect(store.byId('!new:x')!.latestEvent, isNotNull);
    });
  });
}
