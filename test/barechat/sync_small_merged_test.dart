// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ControlledBackend implements MatrixBackend {
  final reads = <Completer<String?>>[];

  @override
  Future<String?> getRoomNotificationMode(String roomId) {
    final c = Completer<String?>();
    reads.add(c);
    return c.future;
  }

  @override
  Future<void> setRoomNotificationMode(String roomId, String mode) async {}

  @override
  Future<void> unmuteRoom(String roomId, bool encrypted, bool direct) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('sync_from_server_stale_answer_test.dart', () {
    /// Notification-mode reads are answered by a Completer the test controls.

    const room = '!r:localhost';

    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test(
      'a server answer asked for before a local mute cannot undo it',
      () async {
        final backend = _ControlledBackend();
        BareChatBackend.injectTestBackend(backend);
        addTearDown(BareChatBackend.resetBackend);
        final app = AppState();

        final sync = app.syncFromServer(room);
        await Future<void>.delayed(Duration.zero);
        expect(backend.reads, hasLength(1));

        await app.setMuted(room, true);
        expect(app.isMuted(room), isTrue);

        backend.reads.single.complete(null); // stale: "no mode" asked pre-mute
        await sync;
        expect(
          app.isMuted(room),
          isTrue,
          reason: 'stale answer must be dropped',
        );

        // A read asked for after the change is authoritative again.
        final fresh = app.syncFromServer(room);
        await Future<void>.delayed(Duration.zero);
        backend.reads.last.complete(null);
        await fresh;
        expect(app.isMuted(room), isFalse);
        await app.setMuted(room, false);
      },
    );
  });

  group('sync_limited_backfill_test.dart', () {
    // Regression test for the truncated-sync signal.
    //
    // A homeserver that caps the timeline it hands out in an initial /sync says
    // so, and says where the rest of the history lives: the room's timeline
    // arrives with `limited: true` and `prev_batch: "t6"`, and the client is
    // expected to page backwards from that token.
    //
    // BareChat dropped both fields on the way in: BCRoom has no field for either,
    // so a truncated sync is indistinguishable from a complete one. The room then
    // renders the tail it was given and never asks for the rest — a silent,
    // permanent loss of history on any server that caps initial syncs, with no
    // error anywhere to notice it by.
    //
    // Written against `dynamic` on purpose: the test must compile against a tree
    // where the fields DO exist and against one where they don't, so that "red"
    // here means "the capability is missing", not "the suite does not build".

    Map<String, dynamic> _limitedRoom() => {
      'id': '!room:localhost',
      'new_events': [
        {
          'id': r'$t8',
          'sender_id': '@bob:localhost',
          'event_type': 'm.room.message',
          'content': {'body': 'eight', 'msgtype': 'm.text'},
        },
        {
          'id': r'$t7',
          'sender_id': '@bob:localhost',
          'event_type': 'm.room.message',
          'content': {'body': 'seven', 'msgtype': 'm.text'},
        },
      ],
      'limited': true,
      'prev_batch': r'$t6',
    };

    test('a truncated sync tells the model it is truncated', () {
      final dynamic room = BCRoom.fromJson(_limitedRoom());
      expect(
        room.limited,
        isTrue,
        reason:
            'the room must say its timeline is a tail, not the whole '
            'history — otherwise the client cannot know it is missing anything.',
      );
    });

    test('a truncated sync carries the token to page the rest from', () {
      final dynamic room = BCRoom.fromJson(_limitedRoom());
      expect(
        room.prevBatch,
        r'$t6',
        reason:
            'prev_batch is the only pointer to the messages that were left '
            'out; without it the room cannot ever be completed.',
      );
    });

    test('a complete sync claims no truncation (the ordinary case)', () {
      final dynamic room = BCRoom.fromJson({
        'id': '!room:localhost',
        'new_events': const [],
      });
      expect(room.limited, isFalse);
      expect(room.prevBatch, isNull);
    });
  });
}
