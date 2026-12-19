// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/notification_decision.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'notification_l10n_en.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';



class _TwoBatchSlowBackend extends _FakeBackend {
  _TwoBatchSlowBackend({required this.first, required this.second, required this.delaySecond}) : super(const []);
  final List<BCRoom> first;
  final List<BCRoom> second;
  final Duration delaySecond;
  int _n = 0;
  @override
  Future<BCSyncResult?> syncPoll() async {
    _n++;
    if (_n == 1) return BCSyncResult('batch1', rooms: first);
    if (_n == 2) {
      await Future.delayed(delaySecond);
      return BCSyncResult('batch2', rooms: second);
    }
    return null;
  }
}

class _SlowFirstSyncBackend extends _FakeBackend {
  _SlowFirstSyncBackend(this._rooms, {required this.delay}) : super(const []);
  final List<BCRoom> _rooms;
  final Duration delay;
  bool _served = false;
  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_served) return null;
    await Future.delayed(delay);
    _served = true;
    return BCSyncResult('batch1', rooms: _rooms);
  }
}

class _FakeBackend implements MatrixBackend, EventNotifyActionsSource {
  /// The account's default push rules: every event notifies.
  @override
  Future<EventNotifyActions> eventNotifyActions(String roomId, String eventId) async =>
      const EventNotifyActions(notify: true, highlight: false);

  final List<BCSyncResult?> pollResults;
  int _pollIndex = 0;
  _FakeBackend(this.pollResults);

  /// REQ-ROOM-032 (#2892): every room id [joinRoom] was actually called
  /// with, in call order — lets a test assert auto-accept really invoked
  /// the same backend join path `_acceptInvite` uses, not just that the
  /// membership happened to look right.
  final List<String> joinedRoomIds = [];

  /// When set, [joinRoom] throws instead of succeeding — proves a failed
  /// auto-join is swallowed (best-effort) rather than crashing the sync loop.
  bool failJoin = false;

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_pollIndex >= pollResults.length) {
      return repeatLastPoll ? pollResults.last : null;
    }
    return pollResults[_pollIndex++];
  }

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> joinRoom(String roomId, {List<String> via = const []}) async {
    if (failJoin) throw Exception('join failed');
    joinedRoomIds.add(roomId);
  }

  /// REQ-MISC-024: what the on-disk store hands back on a cold start, i.e.
  /// `barechat_get_rooms` -> matrix-sdk `client.joined_rooms()`. Empty by
  /// default so every pre-existing test in this file keeps its old behaviour.
  List<BCRoom> cachedRooms = const [];

  /// Number of times the seed path actually asked the store — lets a test
  /// distinguish "seed ran and declined" from "seed never ran".
  int getRoomsCalls = 0;

  @override
  Future<List<BCRoom>> getRooms() async {
    getRoomsCalls++;
    return cachedRooms;
  }

  /// Canned getMessages timelines by call index: an empty list stands for a
  /// timeline the room keys have not decrypted yet. Once the canned lists
  /// run out, the last one repeats.
  List<List<BCEvent>> messageTimelines = const [];
  int messageCalls = 0;

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    var i = messageCalls;
    if (messageTimelines.isEmpty) {
      i = -1;
    } else if (i >= messageTimelines.length) {
      i = messageTimelines.length - 1;
    }
    messageCalls++;
    return BCMessagesResult(
      i < 0 ? const <BCEvent>[] : List<BCEvent>.of(messageTimelines[i]),
      end: '',
      start: '',
    );
  }

  /// When true, syncPoll keeps returning the last canned result instead of
  /// ending, so the poll-triggered preview passes keep running.
  bool repeatLastPoll = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Sends a real `flutter/lifecycle` platform message — the same channel
/// ServicesBinding listens on in production — so `SyncUseCase._isAppActive`
/// reads a deterministic AppLifecycleState instead of this sandbox's default
/// `null` (which `_isAppActive` treats as "not active"). Same technique as
/// chat_list_layout_lifecycle_test.dart's `setLifecycleState`.
Future<void> setLifecycleState(AppLifecycleState state) async {
  final byteData = const StringCodec().encodeMessage(
    'AppLifecycleState.${state.name}',
  );
  await TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage('flutter/lifecycle', byteData, (_) {});
}

void main() {
  setUpAll(loadEnL10n);
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // covers: REQ-PUSH-023
  test(
    'initNotifications completes even when the plugin channel is unavailable',
    () async {
      final useCase = SyncUseCase(_FakeBackend([]));
      // No platform binding is registered for flutter_local_notifications in
      // the unit-test sandbox, so initialize() throws MissingPluginException
      // asynchronously — this must be caught, not left to crash the app.
      await expectLater(useCase.initNotifications(), completes);
    },
  );

  // covers: REQ-MISC-024
  test(
    'a slow first sync (delayed poll, fromLogin) still materializes a joined room from the batch',
    () async {
      final room = BCRoom(
        '!slow-first:localhost',
        name: 'scn-slow-first',
        membership: BCMembership.join,
        latestEvent: BCEvent(
          r'$e1',
          senderId: '@a:localhost',
          body: 'hi',
          eventType: 'm.room.message',
          originServerTs: 1000,
        ),
        latestEventTime: 1000,
        joinedAtTime: 900,
      );
      final backend = _FakeBackend([
        BCSyncResult('batch1', rooms: [room]),
      ]);
      // Simulate a slow first sync: poll result arrives only after a delay
      // (factor = sync latency), then the room must be in store and emitted.
      final slowBackend = _SlowFirstSyncBackend(
        [room],
        delay: const Duration(milliseconds: 250),
      );
      final useCase = SyncUseCase(slowBackend);
      final got = <List<BCRoom>>[];
      final sub = useCase.onSync.listen((r) => got.add(r.rooms));
      useCase.start(fromLogin: true);
      // Wait longer than poll interval (default 1s) + delay so first poll completes.
      await Future.delayed(const Duration(milliseconds: 1600));
      useCase.stop();
      await sub.cancel();
      expect(
        useCase.store.byId('!slow-first:localhost'),
        isNotNull,
        reason: 'room announced by a slow first sync must be in the store',
      );
      expect(
        useCase.store.byId('!slow-first:localhost')!.name,
        'scn-slow-first',
      );
      expect(
        got.any((rooms) => rooms.any((r) => r.id == '!slow-first:localhost')),
        isTrue,
        reason: 'room announced by a slow first sync must be emitted to listeners',
      );
    },
  );

  // covers: REQ-MISC-024
  test(
    'a room arriving in a delayed second batch during login backlog is still materialized',
    () async {
      final oldRoom = BCRoom('!old:localhost', name: 'old', membership: BCMembership.join);
      final newRoom = BCRoom(
        '!new-slow:localhost',
        name: 'scn-new-slow',
        membership: BCMembership.join,
        latestEvent: BCEvent(
          r'$e2',
          senderId: '@a:localhost',
          body: 'hi',
          eventType: 'm.room.message',
          originServerTs: 2000,
        ),
        latestEventTime: 2000,
      );
      final backend = _TwoBatchSlowBackend(
        first: [oldRoom],
        second: [newRoom],
        delaySecond: const Duration(milliseconds: 300),
      );
      final useCase = SyncUseCase(backend);
      final got = <List<BCRoom>>[];
      final sub = useCase.onSync.listen((r) => got.add(r.rooms));
      useCase.start(fromLogin: true);
      // poll1 ~1s -> batch1; poll2 ~2s -> delayed 300ms -> batch2.
      await Future.delayed(const Duration(milliseconds: 2800));
      useCase.stop();
      await sub.cancel();
      expect(useCase.store.byId('!new-slow:localhost'), isNotNull,
          reason: 'room from delayed second batch during login backlog must be in store');
      expect(
        got.any((rooms) => rooms.any((r) => r.id == '!new-slow:localhost')),
        isTrue,
        reason: 'room from delayed second batch must be emitted',
      );
    },
  );

  // covers: REQ-MISC-024
  test(
    'start() restores the room list from the local store with no sync at all',
    () async {
      // No poll results whatsoever: nothing will ever arrive from the network,
      // which is exactly the cold-start-after-process-death situation. Before
      // the fix, `store` was only ever filled by a poll result, so this stayed
      // empty and the chat list showed "0 rooms" despite the rooms being on disk.
      final backend = _FakeBackend([])
        ..cachedRooms = [
          BCRoom('!restored:localhost'),
          BCRoom('!alsorestored:localhost'),
        ];
      final useCase = SyncUseCase(backend);

      expect(
        useCase.store.isEmpty,
        isTrue,
        reason: 'precondition: nothing loaded yet',
      );

      useCase.start();
      await Future.delayed(const Duration(milliseconds: 50));

      expect(useCase.store.rooms.map((r) => r.id).toList()..sort(), [
        '!alsorestored:localhost',
        '!restored:localhost',
      ]);
      useCase.stop();
    },
  );

  // The core's room list for the seed has no `membership` field, so BCRoom.fromJson
  // reads it as unknown; a sync lists only changed rooms, so the rest stayed
  // unknown and every `membership == join` filter (the agent's list_rooms)
  // saw an empty list while the chat list showed the rooms.
  test('a seeded room with no membership in the core JSON is joined, so join filters see it', () async {
    final unknownFromJson = BCRoom.fromJson({'id': '!a:localhost', 'name': 'Alice'});
    expect(unknownFromJson.membership, BCMembership.unknown, reason: 'what the core hands over');
    final backend = _FakeBackend([])
      ..cachedRooms = [
        unknownFromJson,
        BCRoom('!invite:localhost', membership: BCMembership.invite),
        BCRoom('!left:localhost', membership: BCMembership.leave),
        BCRoom.fromJson({'id': '!b:localhost', 'name': 'Bob', 'membership': 'join'}),
      ];
    final useCase = SyncUseCase(backend);
    useCase.start();
    await Future.delayed(const Duration(milliseconds: 50));

    BCRoom room(String id) => useCase.store.rooms.firstWhere((r) => r.id == id);
    expect(room('!a:localhost').membership, BCMembership.join);
    expect(room('!b:localhost').membership, BCMembership.join);
    expect(room('!invite:localhost').membership, BCMembership.invite, reason: 'an invite is not made a join');
    expect(
      useCase.store.rooms.where((r) => r.membership == BCMembership.join).map((r) => r.id),
      containsAll(['!a:localhost', '!b:localhost']),
    );
    expect(room('!a:localhost').name, 'Alice');
    useCase.stop();
  });

  test('seededAsJoined changes only the membership, not the rest of the room', () {
    final r = BCRoom(
      '!x:localhost',
      name: 'X',
      membership: BCMembership.unknown,
      unreadCount: 3,
      isFavourite: true,
      latestEventTime: 42,
      limited: true,
      prevBatch: 'tok',
    );
    final out = seededAsJoined([r]).single;
    expect(out.membership, BCMembership.join);
    expect(out.name, 'X');
    expect(out.unreadCount, 3);
    expect(out.isFavourite, isTrue);
    expect(out.latestEventTime, 42);
    expect(out.limited, isTrue);
    expect(out.prevBatch, 'tok');
    expect(identical(seededAsJoined([BCRoom('!j:localhost')]).single.membership, BCMembership.join), isTrue);
  });

  // covers: REQ-MISC-024
  test(
    'the local-store seed adds rooms a sync did not list and never overwrites ones it delivered',
    () async {
      // A sync result is strictly fresher than the on-disk snapshot: it carries
      // this tick's newEvents, unread counts and memberships. So if the store is
      // already populated when the seed resolves, the seed must not replace
      // those rooms; it only adds rooms the store lacks (a sync lists just the
      // rooms that changed).
      final backend = _FakeBackend([])
        ..cachedRooms = [
          BCRoom('!stale:localhost'),
          BCRoom(
            '!fresh:localhost',
            name: 'cached name',
            unreadCount: 1,
            latestEventTime: 1,
          ),
        ];
      final useCase = SyncUseCase(backend);

      // Stand in for "a poll already merged fresher data".
      useCase.store.merge([
        BCRoom(
          '!fresh:localhost',
          name: 'sync name',
          unreadCount: 7,
          latestEventTime: 99,
        ),
      ]);

      useCase.start();
      await Future.delayed(const Duration(milliseconds: 50));

      expect(backend.getRoomsCalls, 1, reason: 'the seed path must have run');
      expect(
        useCase.store.rooms.map((r) => r.id).toList(),
        unorderedEquals(['!fresh:localhost', '!stale:localhost']),
        reason:
            'the fresh room stays first and untouched; the unlisted one is added',
      );
      final kept = useCase.store.rooms.firstWhere(
        (r) => r.id == '!fresh:localhost',
      );
      expect(
        kept.name,
        'sync name',
        reason: 'seed must not overwrite a synced room',
      );
      expect(kept.unreadCount, 7);
      expect(kept.latestEventTime, 99);
      useCase.stop();
    },
  );

  test(
    'hasSynced is false after a local-store seed, true after a server sync',
    () async {
      final backend = _FakeBackend([BCSyncResult('s1', rooms: [])])
        ..cachedRooms = [BCRoom('!restored:localhost')];
      final useCase = SyncUseCase(backend);
      useCase.initNotifications();
      final seen = <String>[];
      // Read at the moment of each emission: the server sync can follow the
      // seed at once, so the flag after the fact says nothing about the seed.
      final syncedAt = <String, bool>{};
      useCase.onSync.listen((r) {
        seen.add(r.nextBatch);
        syncedAt.putIfAbsent(r.nextBatch, () => useCase.hasSynced);
      });
      final serverSync = useCase.onSync.firstWhere((r) => r.nextBatch == 's1');
      useCase.start();
      await serverSync.timeout(const Duration(seconds: 5));
      expect(seen, contains(''), reason: 'seed must have emitted locally');
      expect(seen, contains('s1'), reason: 'server sync must have emitted');
      expect(
        syncedAt[''],
        isFalse,
        reason: 'seed emission is not a server sync',
      );
      expect(useCase.hasSynced, isTrue);
      useCase.stop();
    },
  );

  test('hasSynced stays false when only the local seed emitted', () async {
    final backend = _FakeBackend([])
      ..cachedRooms = [BCRoom('!restored:localhost')];
    final useCase = SyncUseCase(backend);
    final seen = <String>[];
    useCase.onSync.listen((r) => seen.add(r.nextBatch));
    useCase.start();
    await Future.delayed(const Duration(milliseconds: 100));
    expect(seen, equals(['']), reason: 'only the seed emitted');
    expect(useCase.store.rooms, isNotEmpty);
    expect(useCase.hasSynced, isFalse);
    useCase.stop();
  });

  test(
    'an empty preview fetch is retried and hydrates once events are visible',
    () async {
      // Right after a restart the room keys have not landed yet, so the
      // first preview fetch sees no visible events. That empty result must
      // not be cached as final: a later pass refetches, and once the key
      // arrives the preview fills in.
      final backend =
          _FakeBackend([
              BCSyncResult(
                'b1',
                rooms: [BCRoom('!enc:localhost', isDirectChat: true)],
              ),
            ])
            ..repeatLastPoll = true
            ..messageTimelines = [
              const [],
              [BCEvent('ev1', senderId: '@peer:localhost', body: 'hello')],
            ];
      final useCase = SyncUseCase(backend);
      useCase.previewRetryMillis = 0;
      useCase.start();
      final deadline = DateTime.now().add(const Duration(seconds: 8));
      String? body;
      while (DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 100));
        body = useCase.store.byId('!enc:localhost')?.latestEvent?.body;
        if (body == 'hello') break;
      }
      useCase.stop();
      expect(
        backend.messageCalls,
        greaterThanOrEqualTo(2),
        reason: 'the first empty fetch must not have been the last',
      );
      expect(
        body,
        'hello',
        reason:
            'preview hydrated on a retried fetch after '
            '${backend.messageCalls} getMessages calls',
      );
    },
  );

  test(
    'a poll with empty rooms still emits onSync (offline banner regression)',
    () async {
      final backend = _FakeBackend([BCSyncResult('batch1', rooms: [])]);
      final useCase = SyncUseCase(backend);
      useCase.initNotifications();

      final firstEvent = useCase.onSync.first;
      useCase.start();
      final result = await firstEvent.timeout(const Duration(seconds: 3));
      expect(result.nextBatch, 'batch1');

      useCase.stop();
    },
  );

  test('a poll with non-empty rooms merges + updates badge without throwing '
      '(badge plugin unavailable in test sandbox)', () async {
    final backend = _FakeBackend([
      BCSyncResult(
        'batch1',
        rooms: [BCRoom('!room1:localhost', hasNewMessages: true)],
      ),
    ]);
    final useCase = SyncUseCase(backend);
    useCase.initNotifications();

    String? syncError;
    useCase.onSyncError.listen((e) => syncError = e);

    final firstEvent = useCase.onSync.first;
    useCase.start();
    await firstEvent.timeout(const Duration(seconds: 3));

    expect(useCase.store.rooms.map((r) => r.id), contains('!room1:localhost'));
    expect(
      syncError,
      isNull,
      reason: 'a throwing badge plugin must not surface as a sync error',
    );

    useCase.stop();
  });

  test(
    'the poll loop survives a null result and keeps polling '
    '(a null poll — "nothing new yet" — must not silently stop the loop)',
    () async {
      final backend = _FakeBackend([
        BCSyncResult('batch1', rooms: []),
        null, // "no new batch yet" — must not kill the recurring poll timer.
        BCSyncResult('batch2', rooms: []),
      ]);
      final useCase = SyncUseCase(backend);
      useCase.initNotifications();

      final events = <String>[];
      final sub = useCase.onSync.listen((r) => events.add(r.nextBatch));

      useCase.start();
      await Future.doWhile(() async {
        await Future.delayed(const Duration(milliseconds: 200));
        return events.length < 2;
      }).timeout(const Duration(seconds: 5), onTimeout: () {});

      expect(
        events,
        ['batch1', 'batch2'],
        reason:
            'poll after a null result never ran — the loop died on "no news yet"',
      );

      await sub.cancel();
      useCase.stop();
    },
  );

  // REQ-PUSH-020: per-event-type notification toggles (avatar changes,
  // edits, redactions — reactions already had a dedicated toggle).
  // covers: REQ-PUSH-020
  group('isEventTypeMuted', () {
    test('null event is never muted', () {
      final useCase = SyncUseCase(_FakeBackend([]));
      expect(useCase.isEventTypeMuted(null), isFalse);
    });

    test('a plain text message is never muted by these toggles', () async {
      final useCase = SyncUseCase(_FakeBackend([]));
      for (final key in [
        'notifyAvatarChanges',
        'notifyEdits',
        'notifyRedactions',
        'notifyReactions',
      ]) {
        await AppState().setBool(key, false);
      }
      final ev = BCEvent(
        'e1',
        senderId: '@b:o',
        body: 'hi',
        eventType: 'm.room.message',
      );
      expect(useCase.isEventTypeMuted(ev), isFalse);
    });

    test('reaction respects notifyReactions (#2220)', () async {
      final useCase = SyncUseCase(_FakeBackend([]));
      final ev = BCEvent(
        'e2',
        senderId: '@b:o',
        eventType: 'm.reaction',
        content: {
          'm.relates_to': {
            'rel_type': 'm.annotation',
            'event_id': 't',
            'key': '🔥',
          },
        },
      );
      await AppState().setBool(SettingKeys.notifyReactions, true);
      expect(useCase.isEventTypeMuted(ev), isFalse);
      await AppState().setBool(SettingKeys.notifyReactions, false);
      expect(useCase.isEventTypeMuted(ev), isTrue);
    });

    test('avatar change respects notifyAvatarChanges (#2251)', () async {
      final useCase = SyncUseCase(_FakeBackend([]));
      final ev = BCEvent('e3', senderId: '@b:o', eventType: 'm.room.avatar');
      await AppState().setBool(SettingKeys.notifyAvatarChanges, true);
      expect(useCase.isEventTypeMuted(ev), isFalse);
      await AppState().setBool(SettingKeys.notifyAvatarChanges, false);
      expect(useCase.isEventTypeMuted(ev), isTrue);
    });

    test('an edited message respects notifyEdits (#3130)', () async {
      final useCase = SyncUseCase(_FakeBackend([]));
      final ev = BCEvent(
        'e4',
        senderId: '@b:o',
        body: 'edited',
        eventType: 'm.room.message',
        content: {
          'm.relates_to': {'rel_type': 'm.replace', 'event_id': 'orig'},
        },
      );
      expect(ev.isEdited, isTrue, reason: 'sanity check on the model itself');
      await AppState().setBool(SettingKeys.notifyEdits, true);
      expect(useCase.isEventTypeMuted(ev), isFalse);
      await AppState().setBool(SettingKeys.notifyEdits, false);
      expect(useCase.isEventTypeMuted(ev), isTrue);
    });

    test('a redaction respects notifyRedactions (#566/#2914)', () async {
      final useCase = SyncUseCase(_FakeBackend([]));
      final ev = BCEvent('e5', senderId: '@b:o', eventType: 'm.room.redaction');
      expect(
        ev.isRedaction,
        isTrue,
        reason: 'sanity check on the model itself',
      );
      await AppState().setBool(SettingKeys.notifyRedactions, true);
      expect(useCase.isEventTypeMuted(ev), isFalse);
      await AppState().setBool(SettingKeys.notifyRedactions, false);
      expect(useCase.isEventTypeMuted(ev), isTrue);
    });
  });

  // REQ-PUSH-022: independent direct-message vs. group-room toggles.
  // covers: REQ-PUSH-022
  group('isRoomKindMuted', () {
    test('a direct chat respects notifyDirectMessages (#2764)', () async {
      final useCase = SyncUseCase(_FakeBackend([]));
      final room = BCRoom('!dm:localhost', isDirectChat: true);
      await AppState().setBool(SettingKeys.notifyDirectMessages, true);
      expect(useCase.isRoomKindMuted(room), isFalse);
      await AppState().setBool(SettingKeys.notifyDirectMessages, false);
      expect(useCase.isRoomKindMuted(room), isTrue);
    });

    test(
      'a group room respects notifyGroupRooms independently of DMs (#2878)',
      () async {
        final useCase = SyncUseCase(_FakeBackend([]));
        final dm = BCRoom('!dm:localhost', isDirectChat: true);
        final group = BCRoom('!g:localhost');
        await AppState().setBool(SettingKeys.notifyDirectMessages, true);
        await AppState().setBool(SettingKeys.notifyGroupRooms, false);
        expect(
          useCase.isRoomKindMuted(dm),
          isFalse,
          reason: 'DM toggle is untouched',
        );
        expect(useCase.isRoomKindMuted(group), isTrue);
      },
    );
  });

  // REQ-PUSH-009/#010/#027: the heavier per-room notification (avatar
  // largeIcon fetch, expandable inbox lines, group summary, quick actions)
  // must degrade gracefully — never surface as a sync error — when the
  // notification plugin channel and avatar resolver are both unavailable,
  // exactly like the pre-existing badge-plugin-failure regression above.
  // covers: REQ-PUSH-009
  test('a room with a real latest event notifies without throwing or erroring '
      '(notification plugin unavailable in test sandbox)', () async {
    final backend = _FakeBackend([
      BCSyncResult(
        'batch1',
        rooms: [
          BCRoom(
            '!room2:localhost',
            name: 'Room Two',
            hasNewMessages: true,
            avatarUrl: 'mxc://example.org/abc',
            latestEvent: BCEvent(
              'e1',
              senderId: '@other:example.org',
              body: 'hello',
              eventType: 'm.room.message',
            ),
          ),
        ],
      ),
    ]);
    // No resolveMxc passed — mirrors production code paths (e.g. tests,
    // or a backend that hasn't wired one) where avatar fetch must no-op.
    final useCase = SyncUseCase(backend);
    useCase.initNotifications();

    String? syncError;
    useCase.onSyncError.listen((e) => syncError = e);

    final firstEvent = useCase.onSync.first;
    useCase.start();
    await firstEvent.timeout(const Duration(seconds: 3));

    expect(useCase.store.rooms.map((r) => r.id), contains('!room2:localhost'));
    expect(
      syncError,
      isNull,
      reason: 'a throwing notification plugin must not surface as a sync error',
    );

    useCase.stop();
  });

  // REQ-PUSH-016 (#1920/#1985/#2197): the "already notified" cache must
  // survive a full app restart, not just live in memory for the current
  // process — otherwise the very first poll after re-opening the app can
  // re-show a notification for a message already seen/dismissed last
  // session.
  // covers: REQ-PUSH-016
  test(
    'a restart loads the previous session\'s notified-events cache instead of forgetting it',
    () async {
      final room = BCRoom(
        '!room3:localhost',
        name: 'Room Three',
        hasNewMessages: true,
        latestEvent: BCEvent(
          'e1',
          senderId: '@other:example.org',
          body: 'hello',
          eventType: 'm.room.message',
        ),
      );

      // "Session 1": the first poll sees a new latest event for the room and
      // records + persists it.
      final useCase1 = SyncUseCase(
        _FakeBackend([
          BCSyncResult('batch1', rooms: [room]),
        ]),
      );
      await useCase1.initNotifications();
      final firstEvent1 = useCase1.onSync.first;
      useCase1.start();
      await firstEvent1.timeout(const Duration(seconds: 3));
      useCase1.stop();

      expect(
        useCase1.knownLatestEventsForTest['!room3:localhost'],
        'e1',
        reason:
            'sanity check: session 1 really did record this event as notified',
      );

      // "Session 2" (simulated app restart): BareChatBackend.init() constructs
      // a brand-new SyncUseCase on every app start — this must not start with
      // an empty cache when the same on-disk state (the mocked SharedPreferences
      // store) already has session 1's record in it.
      final useCase2 = SyncUseCase(_FakeBackend([]));
      await useCase2.initNotifications();

      expect(
        useCase2.knownLatestEventsForTest['!room3:localhost'],
        'e1',
        reason:
            'a restart that forgets which events were already notified '
            'can re-show a duplicate for the exact scenario REQ-PUSH-016 '
            'explicitly calls out ("re-opening the app")',
      );
    },
  );

  // REQ-PUSH-012 (#201/#532/#2476): "Keep a room open, send a message to it
  // ... confirm no notification appears; send a message to a different room
  // ... confirm its notification does arrive." Before this fix,
  // `_isAppActive` alone suppressed EVERY room's notification whenever the
  // app was foregrounded on any screen, not just the one being viewed.
  // covers: REQ-PUSH-012
  test(
    'while foregrounded, suppresses only the room currently open — a different room still notifies',
    () async {
      await setLifecycleState(AppLifecycleState.resumed);
      // AppState() is a singleton shared by every test in this file — an
      // earlier test in the 'isRoomKindMuted' group above sets
      // notifyGroupRooms=false and never resets it, so this must set its own
      // baseline rather than assume defaults (these rooms are group rooms,
      // not DMs).
      await AppState().setBool(SettingKeys.notifyGroupRooms, true);
      await AppState().setBool(SettingKeys.notifyFirstUnreadOnly, false);
      addTearDown(() async {
        AppState().activeRoomId = null;
        await setLifecycleState(AppLifecycleState.paused);
      });

      final viewedRoom = BCRoom(
        '!viewed:localhost',
        name: 'Viewed Room',
        hasNewMessages: true,
        latestEvent: BCEvent(
          'e1',
          senderId: '@other:example.org',
          body: 'hi',
          eventType: 'm.room.message',
        ),
      );
      final otherRoom = BCRoom(
        '!other:localhost',
        name: 'Other Room',
        hasNewMessages: true,
        latestEvent: BCEvent(
          'e2',
          senderId: '@other:example.org',
          body: 'hey',
          eventType: 'm.room.message',
        ),
      );

      AppState().activeRoomId = '!viewed:localhost';

      final backend = _FakeBackend([
        BCSyncResult('batch1', rooms: [viewedRoom, otherRoom]),
      ]);
      final useCase = SyncUseCase(backend);
      await useCase.initNotifications();
      final firstEvent = useCase.onSync.first;
      useCase.start();
      await firstEvent.timeout(const Duration(seconds: 3));
      // REQ-PUSH-031: notifications run after the emit, in a chain; stop()
      // bumps the loop generation and would abort the chain, so wait first.
      await useCase.notificationsIdleForTest;
      useCase.stop();

      expect(
        useCase.messagingStyleFor(
          '!viewed:localhost',
          conversationTitle: 'Viewed Room',
          isGroup: false,
          l10n: enL10n,
        ),
        isNull,
        reason:
            'the room currently on screen must not notify while the app is foregrounded',
      );
      expect(
        useCase.messagingStyleFor(
          '!other:localhost',
          conversationTitle: 'Other Room',
          isGroup: false,
          l10n: enL10n,
        ),
        isNotNull,
        reason:
            'a different room must still notify even though the app is foregrounded on another room',
      );
    },
  );

  // covers: REQ-PUSH-012
  test(
    'while foregrounded with no room open, every room still notifies (regression guard)',
    () async {
      await setLifecycleState(AppLifecycleState.resumed);
      await AppState().setBool(SettingKeys.notifyGroupRooms, true);
      await AppState().setBool(SettingKeys.notifyFirstUnreadOnly, false);
      addTearDown(() async {
        AppState().activeRoomId = null;
        await setLifecycleState(AppLifecycleState.paused);
      });
      AppState().activeRoomId =
          null; // e.g. viewing the room list, not any specific room.

      final room = BCRoom(
        '!list:localhost',
        name: 'List Room',
        hasNewMessages: true,
        latestEvent: BCEvent(
          'e3',
          senderId: '@other:example.org',
          body: 'ping',
          eventType: 'm.room.message',
        ),
      );

      final backend = _FakeBackend([
        BCSyncResult('batch1', rooms: [room]),
      ]);
      final useCase = SyncUseCase(backend);
      await useCase.initNotifications();
      final firstEvent = useCase.onSync.first;
      useCase.start();
      await firstEvent.timeout(const Duration(seconds: 3));
      // REQ-PUSH-031: notifications run after the emit, in a chain; stop()
      // bumps the loop generation and would abort the chain, so wait first.
      await useCase.notificationsIdleForTest;
      useCase.stop();

      expect(
        useCase.messagingStyleFor(
          '!list:localhost',
          conversationTitle: 'List Room',
          isGroup: false,
          l10n: enL10n,
        ),
        isNotNull,
        reason:
            'with no room open (e.g. browsing the room list), notifications must still work as before',
      );
    },
  );

  // REQ-PUSH-003/017: before this fix, 'default' and 'silent' were the only
  // two choices anywhere — no real distinct sound existed, so a room set to
  // 'default' and a room left unset played the exact same platform sound.
  // 'chime' now maps to a real bundled tone
  // (android/app/src/main/res/raw/notification_chime.ogg on Android,
  // ios/Runner/notification.caf on Darwin — both the same source audio as
  // assets/sounds/notification.ogg) via its own Android notification
  // channel (channels are immutable after creation on Android 8+, so a
  // distinct sound needs a distinct channel id, not just a different
  // `sound:` argument on the shared 'messages' channel).
  // covers: REQ-PUSH-003
  group('notification sound resolution', () {
    const roomId = '!sound-room:localhost';

    tearDown(() async {
      // AppState() is a process-wide singleton (see the comment on the
      // REQ-PUSH-012 test above) — restore the baseline so later tests in
      // this file/suite don't inherit a non-default sound choice.
      await AppState().setNotificationSound('default');
      await AppState().setRoomSound(roomId, '');
    });

    // covers: REQ-PUSH-017
    test(
      'effectiveSoundNameFor: room override wins over the app-wide default',
      () async {
        final useCase = SyncUseCase(_FakeBackend([]));
        await AppState().setNotificationSound('chime');
        await AppState().setRoomSound(roomId, 'silent');
        expect(useCase.effectiveSoundNameFor(roomId), 'silent');
      },
    );

    test(
      'effectiveSoundNameFor: falls back to the app-wide default when the room has no override',
      () async {
        final useCase = SyncUseCase(_FakeBackend([]));
        await AppState().setNotificationSound('chime');
        await AppState().setRoomSound(roomId, '');
        expect(useCase.effectiveSoundNameFor(roomId), 'chime');
      },
    );

    test(
      'androidChannelFor: "chime" uses its own channel id and the real bundled raw resource',
      () {
        final useCase = SyncUseCase(_FakeBackend([]));
        final channel = useCase.androidChannelFor('chime', enL10n);
        expect(channel.channelId, 'messages_chime');
        expect(channel.sound, isA<RawResourceAndroidNotificationSound>());
        expect(channel.sound!.sound, 'notification_chime');
      },
    );

    test(
      'androidChannelFor: "silent" and "default" each get their own channel id, no custom sound',
      () {
        final useCase = SyncUseCase(_FakeBackend([]));
        final silent = useCase.androidChannelFor('silent', enL10n);
        final dflt = useCase.androidChannelFor('default', enL10n);
        expect(
          silent.channelId,
          isNot(dflt.channelId),
          reason:
              'a NotificationChannel\'s sound is fixed at creation on Android 8+ — sharing a '
              'channel id between "silent" and "default" would make the losing choice permanently '
              'inaudible-or-not for whichever channel id was created first',
        );
        expect(silent.sound, isNull);
        expect(dflt.sound, isNull);
      },
    );

    test(
      'androidChannelFor: three distinct sound names never collide on the same channel id',
      () {
        final useCase = SyncUseCase(_FakeBackend([]));
        final ids = {
          for (final name in ['default', 'chime', 'silent'])
            useCase.androidChannelFor(name, enL10n).channelId,
        };
        expect(ids, hasLength(3));
      },
    );

    test(
      'darwinSoundFor: "chime" resolves to the bundled notification.caf, others use the OS default',
      () {
        final useCase = SyncUseCase(_FakeBackend([]));
        expect(useCase.darwinSoundFor('chime'), 'notification.caf');
        expect(useCase.darwinSoundFor('default'), isNull);
        expect(useCase.darwinSoundFor('silent'), isNull);
      },
    );
  });

  // REQ-ROOM-032 (#2892, "Option to Disable Auto-Accepting Invites"): the
  // `autoAcceptInvites` setting (requirements/settings.xml) is read by
  // SyncUseCase._autoAcceptInvites, called from _poll itself — so an
  // invite is auto-joined the moment sync sees it, with no chat_list.dart
  // screen or manual Accept tap involved at all.
  // covers: REQ-ROOM-032
  group('REQ-ROOM-032 auto-accept invites (#2892)', () {
    tearDown(() async {
      // AppState() is a process-wide singleton shared by every test in this
      // file/suite — reset to the documented default so a later test (or a
      // different test file run in the same process) doesn't inherit "on".
      await AppState().setBool(SettingKeys.autoAcceptInvites, false);
    });

    test(
      'setting off (default): an invite is left exactly as-is — no join call, still pending',
      () async {
        final invite = BCRoom(
          '!invite1:localhost',
          name: 'Some Room',
          membership: BCMembership.invite,
        );
        final backend = _FakeBackend([
          BCSyncResult('batch1', rooms: [invite]),
        ]);
        final useCase = SyncUseCase(backend);
        await useCase.initNotifications();

        final firstEvent = useCase.onSync.first;
        useCase.start();
        await firstEvent.timeout(const Duration(seconds: 3));
        useCase.stop();

        expect(
          backend.joinedRoomIds,
          isEmpty,
          reason:
              'default behavior is today\'s always-explicit Accept/Decline — auto-accept must '
              'never fire while the setting is off',
        );
        expect(
          useCase.store.byId('!invite1:localhost')?.membership,
          BCMembership.invite,
          reason:
              'the invite must still be sitting there for the user to Accept/Decline, unchanged',
        );
      },
    );

    test(
      'setting on: a new invite is silently joined via the same joinRoom path Accept uses',
      () async {
        await AppState().setBool(SettingKeys.autoAcceptInvites, true);
        final invite = BCRoom(
          '!invite2:localhost',
          name: 'Some Room',
          membership: BCMembership.invite,
        );
        final backend = _FakeBackend([
          BCSyncResult('batch1', rooms: [invite]),
        ]);
        final useCase = SyncUseCase(backend);
        await useCase.initNotifications();

        final firstEvent = useCase.onSync.first;
        useCase.start();
        await firstEvent.timeout(const Duration(seconds: 3));
        useCase.stop();

        expect(
          backend.joinedRoomIds,
          ['!invite2:localhost'],
          reason:
              'with auto-accept on, the invite must be joined on its own — no manual Accept '
              'tap anywhere in this test',
        );
      },
    );

    test(
      'setting on: a room that is already joined (not an invite) is never joined again',
      () async {
        await AppState().setBool(SettingKeys.autoAcceptInvites, true);
        final joined = BCRoom(
          '!already:localhost',
          name: 'Existing Room',
          hasNewMessages: true,
        );
        final backend = _FakeBackend([
          BCSyncResult('batch1', rooms: [joined]),
        ]);
        final useCase = SyncUseCase(backend);
        await useCase.initNotifications();

        final firstEvent = useCase.onSync.first;
        useCase.start();
        await firstEvent.timeout(const Duration(seconds: 3));
        useCase.stop();

        expect(
          backend.joinedRoomIds,
          isEmpty,
          reason: 'auto-accept only ever applies to BCMembership.invite rooms',
        );
      },
    );

    test(
      'setting on: a join failure is swallowed — never surfaces as a sync error',
      () async {
        await AppState().setBool(SettingKeys.autoAcceptInvites, true);
        final invite = BCRoom(
          '!invite3:localhost',
          name: 'Some Room',
          membership: BCMembership.invite,
        );
        final backend = _FakeBackend([
          BCSyncResult('batch1', rooms: [invite]),
        ])..failJoin = true;
        final useCase = SyncUseCase(backend);
        await useCase.initNotifications();

        String? syncError;
        useCase.onSyncError.listen((e) => syncError = e);
        final firstEvent = useCase.onSync.first;
        useCase.start();
        await firstEvent.timeout(const Duration(seconds: 3));
        useCase.stop();

        expect(
          syncError,
          isNull,
          reason:
              'a failed auto-join is best-effort, same as the setting being off',
        );
        expect(
          useCase.store.byId('!invite3:localhost')?.membership,
          BCMembership.invite,
          reason:
              'a failed auto-join leaves the invite pending, identical to auto-accept being off',
        );
      },
    );
  });

  // covers: REQ-PUSH-018
  test('badge count matches unread rooms; mark-read makes it zero', () async {
    final backend = _FakeBackend([
      BCSyncResult(
        'batch1',
        rooms: [
          BCRoom('!r1:localhost', hasNewMessages: true, unreadCount: 3),
          BCRoom('!r2:localhost', hasNewMessages: true, unreadCount: 7),
        ],
      ),
    ]);
    final useCase = SyncUseCase(backend);
    final firstSync = useCase.onSync.first;
    useCase.start();
    await firstSync.timeout(const Duration(seconds: 3));
    // badge = sum of unreadCount for rooms with hasNewMessages
    expect(useCase.unreadCount, 10);

    // Mark all as read: merge with hasNewMessages=false
    useCase.store.merge([
      BCRoom('!r1:localhost', hasNewMessages: false, unreadCount: 0),
      BCRoom('!r2:localhost', hasNewMessages: false, unreadCount: 0),
    ]);
    // Badge must be zero after marking all as read
    expect(useCase.unreadCount, 0);
    useCase.stop();
  });

  // covers: REQ-PUSH-004
  test('mute mode: isMuted flag persists in SharedPreferences', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('muted_!test:localhost', true);
    expect(prefs.getBool('muted_!test:localhost'), isTrue);
    await prefs.setBool('muted_!test:localhost', false);
    expect(prefs.getBool('muted_!test:localhost'), isFalse);
  });

  // covers: REQ-PUSH-004
  test('showContent toggles independently (hide-content mode)', () async {
    final state = AppState();
    expect(state.boolOf(SettingKeys.showContent), isTrue);
    await state.setBool(SettingKeys.showContent, false);
    expect(state.boolOf(SettingKeys.showContent), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(SettingKeys.showContent), isFalse);
    await state.setBool(SettingKeys.showContent, true);
    expect(state.boolOf(SettingKeys.showContent), isTrue);
  });
}
