// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Per-room background work after a large first sync: the list is emitted
// before any per-room future completes, nothing already in the sync is asked
// again per room, concurrency is bounded and above one, and a repeat start
// asks for nothing it already knows.

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  final List<BCSyncResult?> polls;
  int _i = 0;
  int stateCalls = 0;
  int membersCalls = 0;
  int inFlight = 0;
  int maxInFlight = 0;
  int completed = 0;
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
  Future<String?> getStateEvent(String roomId, String eventType) async {
    stateCalls++;
    return null;
  }

  @override
  Future<List<BCUser>> getMembers(String roomId) async {
    membersCalls++;
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    await Future.delayed(const Duration(milliseconds: 40));
    inFlight--;
    completed++;
    return [BCUser('@a:localhost', displayName: 'Alice')];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<BCRoom> _rooms() => [
  for (var i = 0; i < 200; i++)
    BCRoom('!r$i:localhost',
        membership: BCMembership.join,
        isEncrypted: true,
        latestEvent: BCEvent('\$e$i',
            senderId: '@a:localhost',
            eventType: 'm.room.message',
            messageType: 'm.text',
            body: 'hi',
            originServerTs: 1000 + i),
        latestEventTime: 1000 + i),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('200 rooms: list first, no state requests, bounded parallel members', (tester) async {
    final backend = _Backend([
      BCSyncResult('b0', rooms: _rooms()),
      BCSyncResult('b1', rooms: const []),
    ]);
    final u = SyncUseCase(backend);
    var completedAtFirstList = -1;
    var firstListRooms = 0;
    u.onSync.listen((r) {
      if (completedAtFirstList < 0 && r.rooms.length == 200) {
        completedAtFirstList = backend.completed;
        firstListRooms = r.rooms.length;
      }
    });
    u.start(fromLogin: true);
    await tester.pump(const Duration(milliseconds: 3000));
    u.stop();
    // stop() does not cancel a poll already in flight: it reschedules a 1 s
    // timer that then sees the loop stopped. Let that run out.
    await tester.pump(const Duration(milliseconds: 1100));
    // (a) list shown before any per-room future finished; no per-room state.
    expect(firstListRooms, 200);
    expect(completedAtFirstList, 0);
    expect(backend.stateCalls, 0);
    // (b) parallel, but never above the limit.
    expect(backend.maxInFlight, greaterThan(1));
    expect(backend.maxInFlight, lessThanOrEqualTo(8));
    expect(backend.membersCalls, 200);
  });
}
