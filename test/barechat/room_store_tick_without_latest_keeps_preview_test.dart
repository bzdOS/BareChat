// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Measurement test: a tick carrying no latest event for a room with the same
// time keeps the shown preview and makes one emit per round (hypothesis of a
// double emit from the preview merge was refuted by this test).
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = '!r:localhost';
const _t = 5000;

BCEvent _msg(String id, int ts) => BCEvent(id,
    senderId: '@a:localhost',
    eventType: 'm.room.message',
    messageType: 'm.text',
    body: 'hi $id',
    originServerTs: ts);

class _Backend implements MatrixBackend {
  final List<BCSyncResult?> polls;
  int _i = 0;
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
  Future<BCMessagesResult> getMessages(String roomId,
          {String? from, int limit = 30}) async =>
      BCMessagesResult([_msg('\$e', _t)]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('tick without latest event and same time keeps the preview', () {
    final store = RoomStore();
    store.merge([
      BCRoom(_id,
          membership: BCMembership.join,
          latestEvent: _msg('\$e', _t),
          latestEventTime: _t),
    ]);
    store.merge([
      BCRoom(_id,
          membership: BCMembership.join, latestEvent: null, latestEventTime: _t),
    ]);
    final r = store.byId(_id)!;
    expect(r.latestEvent?.id, '\$e');
    expect(r.latestEventTime, _t);
  });

  testWidgets('sync rounds without latest event: one emit per tick, preview never gone',
      (tester) async {
    BCRoom tick() => BCRoom(_id,
        membership: BCMembership.join, latestEvent: null, latestEventTime: _t);
    final backend = _Backend([
      BCSyncResult('b0', rooms: [tick()]),
      BCSyncResult('b1', rooms: const []),
      for (var i = 2; i < 8; i++) BCSyncResult('b$i', rooms: [tick()]),
    ]);
    final u = SyncUseCase(backend);
    final emits = <BCSyncResult>[];
    final sub = u.onSync.listen(emits.add);
    u.start(fromLogin: true);
    // Let the backlog close and the preview hydrate.
    await tester.pump(const Duration(milliseconds: 3500));
    expect(u.store.byId(_id)?.latestEvent?.id, '\$e');
    final from = emits.length;
    final perTick = <int>[];
    for (var i = 0; i < 4; i++) {
      final before = emits.length;
      await tester.pump(const Duration(milliseconds: 1000));
      perTick.add(emits.length - before);
    }
    u.stop();
    await tester.pump(const Duration(milliseconds: 1100));
    sub.cancel();
    // ignore: avoid_print
    print('MEASURE emits per tick: $perTick');
    for (final n in perTick) {
      expect(n, lessThanOrEqualTo(1), reason: 'emits per tick: $perTick');
    }
    for (final e in emits.skip(from)) {
      final room = e.rooms.where((r) => r.id == _id).toList();
      expect(room.every((r) => r.latestEvent != null), isTrue,
          reason: 'an emit showed the room without a preview');
    }
  });
}
