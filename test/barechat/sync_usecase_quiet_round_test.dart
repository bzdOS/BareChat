// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-090: A server that answers every sync round with the same pending invites and the
// same read receipts (no timeline) must not make the app rebuild its room list
// and re-run preview hydration once a second: the rounds change nothing the
// user can see.
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  final List<BCSyncResult?> polls;
  int _i = 0;
  int getMessagesCalls = 0;
  _Backend(this.polls);

  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_i >= polls.length) {
      await Future.delayed(const Duration(milliseconds: 20));
      return null;
    }
    return polls[_i++];
  }

  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async => const [];
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    getMessagesCalls++;
    return BCMessagesResult(const []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _msg() => BCEvent(
  '\$m1',
  senderId: '@bob:localhost',
  eventType: 'm.room.message',
  messageType: 'm.text',
  body: 'hi',
  originServerTs: 1000,
);

/// Two invites, one joined room with a preview, one joined room whose history
/// shows nothing (its preview fetch finds no visible event).
List<BCRoom> _round() => [
  BCRoom('!inv1:localhost', membership: BCMembership.invite),
  BCRoom('!inv2:localhost', membership: BCMembership.invite),
  BCRoom(
    '!j1:localhost',
    membership: BCMembership.join,
    latestEvent: _msg(),
    latestEventTime: 1000,
  ),
  BCRoom('!j2:localhost', membership: BCMembership.join),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'identical receipt-only rounds: one emission, no second hydration pass',
    (tester) async {
      final hydratedLines = <String>[];
      final oldPrint = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) {
        if (m != null && m.startsWith('BCSORT hydrated')) hydratedLines.add(m);
      };

      // b0 backlog, b1 (empty) closes it, then the same round again and again.
      final backend = _Backend([
        BCSyncResult('b0', rooms: _round()),
        BCSyncResult('b1', rooms: const []),
        for (var i = 2; i < 6; i++) BCSyncResult('b$i', rooms: _round()),
      ]);
      final u = SyncUseCase(backend);
      final emitted = <String>[];
      u.onSync.listen((r) {
        if (r.nextBatch.isNotEmpty) emitted.add(r.nextBatch);
      });
      u.start(fromLogin: true);
      await tester.pump(const Duration(milliseconds: 4500));
      u.stop();
      await tester.pump(const Duration(milliseconds: 1100));
      debugPrint = oldPrint;

      // b0 and b1 are news (first sight; the empty one closes the backlog). Of
      // the four identical rounds b2..b5 only the first may emit (its merge was
      // already done at b0, so none).
      expect(
        emitted.where((b) => int.parse(b.substring(1)) >= 2),
        isEmpty,
        reason: 'rounds that repeat the stored room list must not be emitted',
      );
      expect(
        backend.getMessagesCalls,
        1,
        reason: '!j2 is tried once in its retry window',
      );
      expect(
        hydratedLines.length,
        4,
        reason: 'one pass over the 4 rooms, none after',
      );
    },
  );

  test('RoomStore.merge says whether the batch changed anything visible', () {
    final store = RoomStore();
    store.merge(_round());
    expect(store.lastMergeChanged, isTrue, reason: 'first sight');
    store.merge(_round());
    expect(store.lastMergeChanged, isFalse, reason: 'same rooms again');
    final changed = _round()
      ..[2] = BCRoom(
        '!j1:localhost',
        membership: BCMembership.join,
        latestEvent: _msg(),
        latestEventTime: 1000,
        notificationCount: 1,
      );
    store.merge(changed);
    expect(store.lastMergeChanged, isTrue, reason: 'unread count moved');
  });
}
