// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Unit tests for the spaces feature block (REQ-ROOM-001/002/004/007/009/013):
// model parsing, RoomStore's space-field merge, unread aggregation, and
// SpaceUseCase's self-reference guard + permission helper. Pure Dart logic —
// no FFI, no widgets.
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/domain/space_usecase.dart';
import 'package:barechat/barechat/ui/chat_controller.dart'
    show describeLoadError, parseTombstone;
import 'package:flutter_test/flutter_test.dart';

/// Records every call so a test can assert the backend was never touched
/// (e.g. the self-reference guard must reject before any FFI round trip).
class _FakeBackend implements MatrixBackend {
  final List<String> calls = [];

  @override
  Future<void> addSpaceChild(
    String spaceId,
    String childRoomId, {
    bool suggested = false,
    String? order,
  }) async {
    calls.add(
      'addSpaceChild($spaceId, $childRoomId, suggested=$suggested, order=$order)',
    );
  }

  @override
  Future<void> removeSpaceChild(String spaceId, String childRoomId) async {
    calls.add('removeSpaceChild($spaceId, $childRoomId)');
  }

  @override
  Future<String?> createSpace({
    String? name,
    String? topic,
    List<String>? inviteUserIds,
  }) async {
    calls.add('createSpace($name)');
    return '!newspace:localhost';
  }

  @override
  Future<List<BCSpaceChild>> getSpaceChildren(String spaceId) async {
    calls.add('getSpaceChildren($spaceId)');
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // covers: REQ-ROOM-008
  group('BCRoom space fields (JSON round-trip from Rust)', () {
    test('parses join_rule, restricted_allow_room_ids and space_children', () {
      final room = BCRoom.fromJson({
        'id': '!space:server.org',
        'is_space': true,
        'join_rule': 'restricted',
        'restricted_allow_room_ids': ['!parent:server.org'],
        'space_children': ['!child1:server.org', '!child2:server.org'],
      });
      expect(room.isSpace, isTrue);
      expect(room.joinRule, 'restricted');
      expect(room.restrictedAllowRoomIds, ['!parent:server.org']);
      expect(room.spaceChildren, ['!child1:server.org', '!child2:server.org']);
    });

    test('defaults when fields absent (plain room, older server)', () {
      final room = BCRoom.fromJson({'id': '!r:server.org'});
      expect(room.joinRule, isNull);
      expect(room.restrictedAllowRoomIds, isEmpty);
      expect(room.spaceChildren, isEmpty);
    });
  });

  group('BCSpaceChild.fromJson', () {
    test('parses via/suggested/order', () {
      final c = BCSpaceChild.fromJson({
        'room_id': '!child:server.org',
        'via': ['server.org'],
        'suggested': true,
        'order': '01',
      });
      expect(c.roomId, '!child:server.org');
      expect(c.via, ['server.org']);
      expect(c.suggested, isTrue);
      expect(c.order, '01');
    });

    test('suggested/order default sanely when absent', () {
      final c = BCSpaceChild.fromJson({'room_id': '!child:server.org'});
      expect(c.suggested, isFalse);
      expect(c.order, isNull);
      expect(c.via, isEmpty);
    });
  });

  // covers: REQ-ROOM-008
  group('RoomStore merge propagates space fields (regression: these used to '
      'be frozen at first-sight, never updated by later incremental syncs)', () {
    BCRoom spaceRoom(
      String id, {
      List<String> children = const [],
      String? joinRule,
    }) =>
        BCRoom(id, isSpace: true, spaceChildren: children, joinRule: joinRule);

    test(
      'spaceChildren updates on a later merge, not just the first sighting',
      () {
        final store = RoomStore();
        store.merge([spaceRoom('!s', children: const [])]);
        expect(store.byId('!s')!.spaceChildren, isEmpty);

        // A room was added to the space server-side; the next sync reports it.
        store.merge([
          spaceRoom('!s', children: const ['!child:server.org']),
        ]);
        expect(store.byId('!s')!.spaceChildren, ['!child:server.org']);
      },
    );

    test('joinRule updates on a later merge', () {
      final store = RoomStore();
      store.merge([spaceRoom('!s', joinRule: 'invite')]);
      expect(store.byId('!s')!.joinRule, 'invite');
      store.merge([spaceRoom('!s', joinRule: 'restricted')]);
      expect(store.byId('!s')!.joinRule, 'restricted');
    });
  });

  // covers: REQ-ROOM-007
  group('aggregatedNotificationCount (REQ-ROOM-007)', () {
    test("a space's own count plus its children's", () {
      final space = BCRoom(
        '!s',
        isSpace: true,
        spaceChildren: ['!a', '!b'],
        notificationCount: 1,
      );
      final rooms = [
        space,
        BCRoom('!a', notificationCount: 2),
        BCRoom('!b', notificationCount: 3),
      ];
      expect(aggregatedNotificationCount(space, rooms), 6);
    });

    test('recurses into nested sub-spaces', () {
      final inner = BCRoom(
        '!inner',
        isSpace: true,
        spaceChildren: ['!leaf'],
        notificationCount: 1,
      );
      final outer = BCRoom(
        '!outer',
        isSpace: true,
        spaceChildren: ['!inner'],
        notificationCount: 1,
      );
      final rooms = [outer, inner, BCRoom('!leaf', notificationCount: 5)];
      expect(aggregatedNotificationCount(outer, rooms), 1 + 1 + 5);
    });

    test('a child room not locally known contributes nothing (not joined)', () {
      final space = BCRoom(
        '!s',
        isSpace: true,
        spaceChildren: ['!unknown'],
        notificationCount: 2,
      );
      expect(aggregatedNotificationCount(space, [space]), 2);
    });

    test(
      'cycle-safe: a space child cycle never infinite-loops or double-counts',
      () {
        // A's only child is B, B's only child is A.
        final a = BCRoom(
          '!a',
          isSpace: true,
          spaceChildren: ['!b'],
          notificationCount: 1,
        );
        final b = BCRoom(
          '!b',
          isSpace: true,
          spaceChildren: ['!a'],
          notificationCount: 2,
        );
        expect(aggregatedNotificationCount(a, [a, b]), 3);
      },
    );
  });

  // covers: REQ-ROOM-007
  group('aggregatedHasUnread (REQ-ROOM-007)', () {
    test('true when a nested child has unread activity', () {
      final inner = BCRoom('!inner', isSpace: true, spaceChildren: ['!leaf']);
      final outer = BCRoom('!outer', isSpace: true, spaceChildren: ['!inner']);
      final leaf = BCRoom('!leaf', hasNewMessages: true);
      expect(aggregatedHasUnread(outer, [outer, inner, leaf]), isTrue);
    });

    test('false when nothing in the hierarchy is unread', () {
      final space = BCRoom('!s', isSpace: true, spaceChildren: ['!a']);
      final child = BCRoom('!a');
      expect(aggregatedHasUnread(space, [space, child]), isFalse);
    });

    test('true for a manually-marked-unread child', () {
      final space = BCRoom('!s', isSpace: true, spaceChildren: ['!a']);
      final child = BCRoom('!a');
      expect(
        aggregatedHasUnread(space, [space, child], manuallyUnread: {'!a'}),
        isTrue,
      );
    });
  });

  group('spaceChildRoomIds (REQ-FIND-009, #2788)', () {
    test('collects every child id from every space room', () {
      final space1 = BCRoom('!s1', isSpace: true, spaceChildren: ['!a', '!b']);
      final space2 = BCRoom('!s2', isSpace: true, spaceChildren: ['!c']);
      final rooms = [
        space1,
        space2,
        BCRoom('!a'),
        BCRoom('!b'),
        BCRoom('!c'),
        BCRoom('!standalone'),
      ];
      expect(spaceChildRoomIds(rooms), {'!a', '!b', '!c'});
    });

    test(
      'a plain room (not a space) contributes nothing even if it has spaceChildren set',
      () {
        // Defensive: spaceChildren should only be populated for real spaces,
        // but the predicate must not trust a non-space room's field anyway.
        final notActuallyASpace = BCRoom(
          '!weird',
          isSpace: false,
          spaceChildren: ['!a'],
        );
        expect(spaceChildRoomIds([notActuallyASpace, BCRoom('!a')]), isEmpty);
      },
    );

    test('no spaces at all yields an empty set', () {
      expect(spaceChildRoomIds([BCRoom('!a'), BCRoom('!b')]), isEmpty);
    });

    test(
      'a room that is itself a space and also a child of another space is still just an id',
      () {
        final outer = BCRoom(
          '!outer',
          isSpace: true,
          spaceChildren: ['!inner'],
        );
        final inner = BCRoom('!inner', isSpace: true, spaceChildren: ['!leaf']);
        final rooms = [outer, inner, BCRoom('!leaf')];
        expect(spaceChildRoomIds(rooms), {'!inner', '!leaf'});
      },
    );
  });

  // covers: REQ-ROOM-009
  group(
    'SpaceUseCase.canManage (REQ-ROOM-009 — power-level gate, mirrors the '
    'existing Admin>=100/Moderator>=50 convention from member_list.dart)',
    () {
      test('admin (PL100) can manage', () {
        final members = [BCUser('@admin:s', powerLevel: 100)];
        expect(SpaceUseCase.canManage(members, '@admin:s'), isTrue);
      });
      test('moderator (PL50) can manage', () {
        final members = [BCUser('@mod:s', powerLevel: 50)];
        expect(SpaceUseCase.canManage(members, '@mod:s'), isTrue);
      });
      test('plain member (PL0) cannot manage', () {
        final members = [BCUser('@user:s', powerLevel: 0)];
        expect(SpaceUseCase.canManage(members, '@user:s'), isFalse);
      });
      test('unknown user id cannot manage', () {
        final members = [BCUser('@user:s', powerLevel: 100)];
        expect(SpaceUseCase.canManage(members, '@someone-else:s'), isFalse);
      });
      test('null user id cannot manage', () {
        expect(
          SpaceUseCase.canManage([BCUser('@user:s', powerLevel: 100)], null),
          isFalse,
        );
      });
    },
  );

  // covers: REQ-ROOM-001
  group('SpaceUseCase.addChild self-reference guard (REQ-ROOM-001)', () {
    test(
      'rejects adding a space as a child of itself, before touching the backend',
      () async {
        final backend = _FakeBackend();
        final useCase = SpaceUseCase(backend);
        await expectLater(
          useCase.addChild('!space:server.org', '!space:server.org'),
          throwsA(isA<ArgumentError>()),
        );
        expect(backend.calls, isEmpty);
      },
    );

    test('a different room id is allowed through to the backend', () async {
      final backend = _FakeBackend();
      final useCase = SpaceUseCase(backend);
      await useCase.addChild(
        '!space:server.org',
        '!room:server.org',
        suggested: true,
      );
      expect(backend.calls, [
        'addSpaceChild(!space:server.org, !room:server.org, suggested=true, order=null)',
      ]);
    });
  });

  // covers: REQ-ROOM-014
  group('parseTombstone (REQ-ROOM-014)', () {
    test('no tombstone: null raw', () {
      final t = parseTombstone(null);
      expect(t.hasTombstone, isFalse);
      expect(t.replacementRoomId, isNull);
    });
    test('no tombstone: empty merged content ("{}")', () {
      final t = parseTombstone('{}');
      expect(t.hasTombstone, isFalse);
    });
    test('tombstone present: extracts replacement_room and body', () {
      final t = parseTombstone(
        '{"replacement_room":"!new:server.org","body":"This room has been replaced"}',
      );
      expect(t.hasTombstone, isTrue);
      expect(t.replacementRoomId, '!new:server.org');
      expect(t.message, 'This room has been replaced');
    });
    test('tombstone with replacement_room but no body', () {
      final t = parseTombstone('{"replacement_room":"!new:server.org"}');
      expect(t.hasTombstone, isTrue);
      expect(t.message, isNull);
    });
    test('malformed JSON is treated as no tombstone, not a crash', () {
      final t = parseTombstone('not json');
      expect(t.hasTombstone, isFalse);
    });
  });

  // REQ-ROOM-014: "If room version is unknown, error message should
  // clearly explain the situation" — previously loadMessages' catch block
  // only did `debugPrint`, invisible to the user, with no distinct message
  // for this specific failure mode at all.
  // covers: REQ-ROOM-014
  group('describeLoadError (REQ-ROOM-014)', () {
    test(
      'an unsupported room version error gets a specific, clear explanation',
      () {
        final msg = describeLoadError(Exception('unsupported room version 12'));
        expect(msg, contains('protocol'));
        expect(
          msg,
          isNot(contains('unsupported room version 12')),
          reason:
              'should be a clean user-facing message, not the raw exception text',
        );
      },
    );

    test(
      'matches case-insensitively and for "unknown room version" phrasing too',
      () {
        expect(
          describeLoadError(Exception('Unknown Room Version')),
          contains('protocol'),
        );
      },
    );

    test(
      'a plain unrelated failure gets a generic "couldn\'t load" message with the reason',
      () {
        final msg = describeLoadError(Exception('connection reset by peer'));
        expect(msg, contains("Couldn't load messages"));
        expect(msg, contains('connection reset by peer'));
      },
    );
  });

  group('SpaceUseCase forwards create/remove/read to the backend', () {
    test('createSpace', () async {
      final backend = _FakeBackend();
      final useCase = SpaceUseCase(backend);
      final id = await useCase.createSpace(name: 'Team');
      expect(id, '!newspace:localhost');
      expect(backend.calls, ['createSpace(Team)']);
    });

    test('removeChild', () async {
      final backend = _FakeBackend();
      final useCase = SpaceUseCase(backend);
      await useCase.removeChild('!space', '!room');
      expect(backend.calls, ['removeSpaceChild(!space, !room)']);
    });

    test('getChildren', () async {
      final backend = _FakeBackend();
      final useCase = SpaceUseCase(backend);
      final children = await useCase.getChildren('!space');
      expect(children, isEmpty);
      expect(backend.calls, ['getSpaceChildren(!space)']);
    });
  });
}
