// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An account with dozens of encrypted rooms whose latest event is
// invisible for the preview must not have its histories fetched again per
// sync batch, nor during the login backlog.
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  final List<BCSyncResult?> polls;
  final Future<BCMessagesResult> Function(String) onMessages;
  int _i = 0;
  final Map<String, int> calls = {};
  _Backend(this.polls, this.onMessages);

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
  }) {
    calls[roomId] = (calls[roomId] ?? 0) + 1;
    return onMessages(roomId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _n = 30;

BCEvent _reaction(int ts) => BCEvent('\$rea$ts',
    senderId: '@x:localhost', eventType: 'm.reaction', originServerTs: ts);

List<BCRoom> _rooms({bool nullLatest = false}) => [
  for (var i = 0; i < _n; i++)
    BCRoom('!r$i:localhost',
        membership: BCMembership.join,
        latestEvent: nullLatest ? null : _reaction(1000 + i),
        latestEventTime: 1000 + i),
];

int _total(_Backend b) => b.calls.values.fold(0, (a, c) => a + c);
int _max(_Backend b) => b.calls.values.fold(0, (a, c) => a > c ? a : c);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // batch 0 = login backlog, batch 1 (empty) closes it, then more batches.
  List<BCSyncResult> polls({bool nullLatest = false}) => [
    BCSyncResult('b0', rooms: _rooms()),
    BCSyncResult('b1', rooms: const []),
    for (var i = 2; i < 6; i++) BCSyncResult('b$i', rooms: _rooms(nullLatest: nullLatest)),
  ];

  testWidgets('fetch fails or finds nothing visible: each room fetched once', (tester) async {
    final backend = _Backend(polls(), (id) async {
      if (id.hashCode.isEven) throw Exception('network');
      return BCMessagesResult([_reaction(1)]);
    });
    final u = SyncUseCase(backend)..start(fromLogin: true);
    await tester.pump(const Duration(milliseconds: 9000));
    u.stop();
    // stop() does not cancel a poll already in flight: it reschedules a 1 s
    // timer that then sees the loop stopped. Let that run out.
    await tester.pump(const Duration(milliseconds: 1100));
    expect(_total(backend), _n);
    expect(_max(backend), 1);
  });

  testWidgets('result found but a later batch drops the preview: no refetch', (tester) async {
    final ev = BCEvent('\$msg',
        senderId: '@a:localhost',
        eventType: 'm.room.message',
        messageType: 'm.text',
        body: 'hi',
        originServerTs: 1);
    final backend = _Backend(
      polls(nullLatest: true),
      (id) async => BCMessagesResult([_reaction(2), ev]),
    );
    final u = SyncUseCase(backend)..start(fromLogin: true);
    await tester.pump(const Duration(milliseconds: 9000));
    u.stop();
    // stop() does not cancel a poll already in flight: it reschedules a 1 s
    // timer that then sees the loop stopped. Let that run out.
    await tester.pump(const Duration(milliseconds: 1100));
    expect(_total(backend), _n);
    expect(_max(backend), 1);
  });

  testWidgets('nothing is fetched during the login backlog', (tester) async {
    final backend = _Backend(
      [BCSyncResult('b0', rooms: _rooms()), BCSyncResult('b1', rooms: _rooms())],
      (id) async => BCMessagesResult([_reaction(1)]),
    );
    final u = SyncUseCase(backend)..start(fromLogin: true);
    await tester.pump(const Duration(milliseconds: 3500));
    u.stop();
    // stop() does not cancel a poll already in flight: it reschedules a 1 s
    // timer that then sees the loop stopped. Let that run out.
    await tester.pump(const Duration(milliseconds: 1100));
    expect(_total(backend), 0);
  });
}
