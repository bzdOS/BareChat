// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-017: RoomStore.merge must not let a room flash-disappear from the
// observable room list on a transient/spurious `leave` that gets reversed by
// a later batch (e.g. a flaky moderation action, or a stray client-side leave
// elsewhere in the app) — see room_store.dart's own doc comment on `merge`
// for the exact one-tick reconciliation rule this is testing. A genuine,
// persistent leave must still eventually remove the room (no permanent chat
// loss regression).
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  BCRoom room(
    String id, {
    String membership = 'join',
    bool isMarkedUnread = false,
  }) => BCRoom.fromJson({
    'id': id,
    'membership': membership,
    'is_marked_unread': isMarkedUnread,
  });

  // The truncated-timeline signal has to survive the store, because the store
  // is what feeds the sync stream the chat controller listens to. A signal
  // that dies here is the same silent history loss as never having parsed it.
  test(
    'a limited room keeps its truncation signal through the store merge',
    () {
      final store = RoomStore();
      store.merge([
        BCRoom.fromJson({
          'id': '!r:server.org',
          'limited': true,
          'prev_batch': r'$t6',
          'new_events': [
            {
              'id': r'$t8',
              'sender_id': '@bob:server.org',
              'event_type': 'm.room.message',
              'content': {'body': 'eight', 'msgtype': 'm.text'},
            },
          ],
        }),
      ]);
      final stored = store.byId('!r:server.org')!;
      expect(stored.limited, isTrue);
      expect(stored.prevBatch, r'$t6');
    },
  );

  // covers: REQ-MISC-017
  group('RoomStore.merge REQ-MISC-017 leave/rejoin race', () {
    test(
      'a leave reversed by a join in the very next tick never removes the room',
      () {
        final store = RoomStore();
        // Tick 1: room is known, joined.
        store.merge([room('!r:server.org', membership: 'join')]);
        expect(store.byId('!r:server.org'), isNotNull);

        // Tick 2: a spurious/transient leave is reported for the room.
        final afterLeave = store.merge([
          room('!r:server.org', membership: 'leave'),
        ]);
        // Not removed yet — still pending reconciliation for one more tick.
        expect(store.byId('!r:server.org'), isNotNull);
        expect(afterLeave.any((r) => r.id == '!r:server.org'), isTrue);

        // Tick 3: the very next batch shows it joined again (the race
        // resolving itself) — must never have disappeared, and must be back
        // to a normal join membership now.
        final afterRejoin = store.merge([
          room('!r:server.org', membership: 'join'),
        ]);
        expect(store.byId('!r:server.org'), isNotNull);
        expect(store.byId('!r:server.org')!.membership, BCMembership.join);
        expect(afterRejoin.any((r) => r.id == '!r:server.org'), isTrue);

        // Tick 4: with nothing further reported for this room, it must stay —
        // reconciliation cleared the pending-leave state, it's not still
        // waiting to be dropped on some later empty tick.
        final afterQuietTick = store.merge(const []);
        expect(store.byId('!r:server.org'), isNotNull);
        expect(afterQuietTick.any((r) => r.id == '!r:server.org'), isTrue);
      },
    );

    test(
      'a leave reconfirmed in the next tick (still leave) defers one more tick, then removes',
      () {
        final store = RoomStore();
        store.merge([room('!r:server.org', membership: 'join')]);

        // Tick 2: leave.
        store.merge([room('!r:server.org', membership: 'leave')]);
        expect(store.byId('!r:server.org'), isNotNull);

        // Tick 3: batch repeats the leave tag (e.g. server re-sends it) —
        // still not removed, grace re-arms rather than removing immediately.
        store.merge([room('!r:server.org', membership: 'leave')]);
        expect(store.byId('!r:server.org'), isNotNull);

        // Tick 4: room is absent from the batch entirely — nothing
        // reconciled it, so it's now confirmed and removed.
        final afterSilence = store.merge(const []);
        expect(store.byId('!r:server.org'), isNull);
        expect(afterSilence.any((r) => r.id == '!r:server.org'), isFalse);
      },
    );

    test(
      'a genuine leave (never reversed) still eventually removes the room — no regression',
      () {
        final store = RoomStore();
        store.merge([room('!r:server.org', membership: 'join')]);
        expect(store.byId('!r:server.org'), isNotNull);

        // The leave is reported once...
        store.merge([room('!r:server.org', membership: 'leave')]);
        expect(store.byId('!r:server.org'), isNotNull);

        // ...and, matching real incremental-sync semantics, a settled room
        // simply stops appearing in any later batch at all. One tick later
        // it must be gone.
        final result = store.merge(const []);
        expect(store.byId('!r:server.org'), isNull);
        expect(result.any((r) => r.id == '!r:server.org'), isFalse);
      },
    );

    test(
      'a room seen for the first time ever as `leave` is not added permanently',
      () {
        final store = RoomStore();
        // Never joined locally before — first mention of this id is a leave
        // (e.g. it left before this client ever caught up to it).
        store.merge([room('!new-room:server.org', membership: 'leave')]);
        // Silence next tick confirms removal.
        final result = store.merge(const []);
        expect(store.byId('!new-room:server.org'), isNull);
        expect(result.any((r) => r.id == '!new-room:server.org'), isFalse);
      },
    );

    test(
      'a room explicitly marked unread is exempted from removal even after a leave',
      () {
        final store = RoomStore();
        store.merge([
          room('!r:server.org', membership: 'join', isMarkedUnread: true),
        ]);
        store.merge([
          room('!r:server.org', membership: 'leave', isMarkedUnread: true),
        ]);
        // Even after the silence tick that would normally confirm removal,
        // the explicit-unread exemption keeps it (same as before this fix).
        store.merge(const []);
        expect(store.byId('!r:server.org'), isNotNull);
      },
    );

    test('an invite reversing a leave also reconciles (not just join)', () {
      final store = RoomStore();
      store.merge([room('!r:server.org', membership: 'join')]);
      store.merge([room('!r:server.org', membership: 'leave')]);
      store.merge([room('!r:server.org', membership: 'invite')]);
      store.merge(const []);
      expect(store.byId('!r:server.org'), isNotNull);
      expect(store.byId('!r:server.org')!.membership, BCMembership.invite);
    });

    test(
      'clear() resets pending-leave bookkeeping (logout / account switch)',
      () {
        final store = RoomStore();
        store.merge([room('!r:server.org', membership: 'join')]);
        store.merge([room('!r:server.org', membership: 'leave')]);
        store.clear();
        expect(store.isEmpty, isTrue);
        // Re-adding the same id fresh after clear() must behave like a brand
        // new room, not inherit stale pending-leave state.
        store.merge([room('!r:server.org', membership: 'join')]);
        final result = store.merge(const []);
        expect(store.byId('!r:server.org'), isNotNull);
        expect(result.any((r) => r.id == '!r:server.org'), isTrue);
      },
    );
  });

  test('unread count stays monotonic until read marker advances', () {
    final store = RoomStore();
    store.merge([
      BCRoom.fromJson({
        'id': '!r:server.org',
        'notification_count': 10,
        'fully_read': null,
        'has_new_messages': true,
      }),
    ]);
    store.merge([
      BCRoom.fromJson({
        'id': '!r:server.org',
        'notification_count': 1,
        'fully_read': null,
        'has_new_messages': true,
      }),
    ]);
    expect(store.byId('!r:server.org')!.notificationCount, 10);
    store.merge([
      BCRoom.fromJson({
        'id': '!r:server.org',
        'notification_count': 0,
        'fully_read': r'$e5',
        'has_new_messages': false,
      }),
    ]);
    expect(store.byId('!r:server.org')!.notificationCount, 0);
  });

  // tc21 S2: core-merged unread fields are used verbatim.
  Map<String, dynamic> unreadRow({
    int n = 0,
    int u = 0,
    bool h = false,
    String fr = r'$e1',
    bool merged = false,
  }) => {
    'id': '!m:server.org',
    'fully_read': fr,
    if (merged) ...{
      'merged_notification_count': n,
      'merged_unread_count': u,
      'merged_has_new_messages': h,
    } else ...{
      'notification_count': n,
      'unread_count': u,
      'has_new_messages': h,
    },
  };

  test('merged_* fields present are taken verbatim even when lower', () {
    final store = RoomStore();
    store.merge([BCRoom.fromJson(unreadRow(n: 5, u: 5, h: true))]);
    // Same fully_read, lower merged values: old rule would keep 5/true.
    store.merge([
      BCRoom.fromJson(unreadRow(n: 2, u: 1, h: false, merged: true)),
    ]);
    final r = store.byId('!m:server.org')!;
    expect(r.notificationCount, 2);
    expect(r.unreadCount, 1);
    expect(r.hasNewMessages, false);
  });

  test('merged_* zero resets counts without a fully_read change', () {
    final store = RoomStore();
    store.merge([BCRoom.fromJson(unreadRow(n: 4, u: 4, h: true))]);
    store.merge([
      BCRoom.fromJson(unreadRow(n: 0, u: 0, h: false, merged: true)),
    ]);
    final r = store.byId('!m:server.org')!;
    expect(r.notificationCount, 0);
    expect(r.hasNewMessages, false);
  });

  test('without merged_* the old monotonic rule still applies', () {
    final store = RoomStore();
    store.merge([BCRoom.fromJson(unreadRow(n: 5, u: 5, h: true))]);
    store.merge([BCRoom.fromJson(unreadRow(n: 2, u: 1, h: false))]);
    final r = store.byId('!m:server.org')!;
    expect(r.notificationCount, 5);
    expect(r.unreadCount, 5);
    expect(r.hasNewMessages, true);
  });

  // The core leaves own_permissions out of a row while the room's power levels
  // are not known; that must not erase permissions an earlier tick reported
  // (canManage of a space, canRedactOthers of a chat would read "not allowed").
  test(
    'a tick without own_permissions keeps the permissions already known',
    () {
      final store = RoomStore();
      store.merge([
        BCRoom.fromJson({
          'id': '!s:x',
          'membership': 'join',
          'own_permissions': {'can_manage_space_children': true},
        }),
      ]);
      store.merge([
        BCRoom.fromJson({'id': '!s:x', 'membership': 'join'}),
      ]);
      final r = store.rooms.firstWhere((r) => r.id == '!s:x');
      expect(r.ownPermissions?.canManageSpaceChildren, isTrue);
    },
  );

  test('a tick with own_permissions replaces the permissions', () {
    final store = RoomStore();
    store.merge([
      BCRoom.fromJson({
        'id': '!s:x',
        'membership': 'join',
        'own_permissions': {'can_manage_space_children': true},
      }),
    ]);
    store.merge([
      BCRoom.fromJson({
        'id': '!s:x',
        'membership': 'join',
        'own_permissions': {'can_manage_space_children': false},
      }),
    ]);
    final r = store.rooms.firstWhere((r) => r.id == '!s:x');
    expect(r.ownPermissions?.canManageSpaceChildren, isFalse);
  });
}
