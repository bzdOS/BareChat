// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-079: a joined room without a preview gets it from the local event
// cache; the network page is only the fallback (cache null, empty, all
// invisible, or a failed cache read).

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend, CachedMessagesSource {
  final List<BCSyncResult?> polls;
  final Future<BCMessagesResult?> Function(String) onCache;
  final Future<BCMessagesResult> Function(String) onNetwork;
  int _i = 0;
  final Map<String, int> networkCalls = {};
  final Map<String, int> cacheCalls = {};
  _Backend(this.polls, this.onCache, this.onNetwork);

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
  Future<BCMessagesResult?> getCachedMessages(String roomId, {int limit = 30}) {
    cacheCalls[roomId] = (cacheCalls[roomId] ?? 0) + 1;
    return onCache(roomId);
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) {
    networkCalls[roomId] = (networkCalls[roomId] ?? 0) + 1;
    return onNetwork(roomId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _room = '!r:localhost';

BCEvent _msg(String id, String body, int ts) => BCEvent(id,
    senderId: '@a:localhost',
    eventType: 'm.room.message',
    messageType: 'm.text',
    body: body,
    originServerTs: ts);

BCEvent _reaction(int ts) => BCEvent('\$rea$ts',
    senderId: '@x:localhost', eventType: 'm.reaction', originServerTs: ts);

Future<SyncUseCase> _run(WidgetTester tester, _Backend b) async {
  final u = SyncUseCase(b)..start();
  await tester.pump(const Duration(milliseconds: 3500));
  u.stop();
  await tester.pump(const Duration(milliseconds: 1100));
  return u;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  List<BCSyncResult> polls() => [
    BCSyncResult('b0', rooms: [
      BCRoom(_room, membership: BCMembership.join, latestEventTime: 1000),
    ]),
    // The empty batch closes the login backlog; previews are filled after it.
    BCSyncResult('b1', rooms: const []),
  ];

  testWidgets('cache has a visible event: preview hydrated, no network call', (tester) async {
    final b = _Backend(
      polls(),
      (_) async => BCMessagesResult([_reaction(1005), _msg('\$m1', 'from cache', 1000)]),
      (_) async => BCMessagesResult([_msg('\$net', 'from network', 9)]),
    );
    final u = await _run(tester, b);
    expect(b.cacheCalls[_room], 1);
    expect(b.networkCalls[_room] ?? 0, 0);
    expect(u.store.byId(_room)?.latestEvent?.body, 'from cache');
  });

  testWidgets('cache null: network fallback called once, preview hydrated', (tester) async {
    final b = _Backend(
      polls(),
      (_) async => null,
      (_) async => BCMessagesResult([_msg('\$net', 'from network', 9)]),
    );
    final u = await _run(tester, b);
    expect(b.networkCalls[_room], 1);
    expect(u.store.byId(_room)?.latestEvent?.body, 'from network');
  });

  testWidgets('cache throws: network fallback still used', (tester) async {
    final b = _Backend(
      polls(),
      (_) async => throw Exception('db locked'),
      (_) async => BCMessagesResult([_msg('\$net', 'from network', 9)]),
    );
    final u = await _run(tester, b);
    expect(b.networkCalls[_room], 1);
    expect(u.store.byId(_room)?.latestEvent?.body, 'from network');
  });

  testWidgets('cache empty or only invisible events: network fallback used', (tester) async {
    for (final cached in [
      BCMessagesResult(const []),
      BCMessagesResult([_reaction(3)]),
    ]) {
      final b = _Backend(
        polls(),
        (_) async => cached,
        (_) async => BCMessagesResult([_msg('\$net', 'from network', 9)]),
      );
      final u = await _run(tester, b);
      expect(b.networkCalls[_room], 1);
      expect(u.store.byId(_room)?.latestEvent?.body, 'from network');
    }
  });

  // After a restart the cache can hold an older message than the room's real
  // latest (the newest never reached it before the process died): the preview
  // must not settle on that older one, the network page is asked instead.
  testWidgets('cache newest older than the room latest time: network asked, newest shown', (tester) async {
    final b = _Backend(
      polls(),
      (_) async => BCMessagesResult([_msg('\$old', 'hello-old', 400)]),
      (_) async => BCMessagesResult([_msg('\$new', 'last-new', 1000), _msg('\$old', 'hello-old', 400)]),
    );
    final u = await _run(tester, b);
    expect(b.networkCalls[_room], 1);
    expect(u.store.byId(_room)?.latestEvent?.body, 'last-new');
  });

  testWidgets('cache older than latest and network fails: cached preview kept', (tester) async {
    final b = _Backend(
      polls(),
      (_) async => BCMessagesResult([_msg('\$old', 'hello-old', 400)]),
      (_) async => throw Exception('offline'),
    );
    final u = await _run(tester, b);
    expect(u.store.byId(_room)?.latestEvent?.body, 'hello-old');
  });
}
