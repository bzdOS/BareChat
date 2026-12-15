// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-075 / REQ-CHAT-078: opening a room shows the cached page at once
// and the network page then replaces it; a late cache answer is ignored; a
// network failure keeps the cache; a null cache never shows an empty room.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!cache:localhost';

BCEvent _ev(String id) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: id,
  messageType: 'm.text',
  eventType: 'm.room.message',
);

class _FakeBackend implements MatrixBackend, CachedMessagesSource {
  final cache = Completer<BCMessagesResult?>();
  final network = Completer<BCMessagesResult>();
  final getMessagesFrom = <String?>[];

  @override
  String? get userId => '@me:localhost';

  @override
  Future<BCMessagesResult?> getCachedMessages(String roomId, {int limit = 30}) =>
      cache.future;

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) {
    getMessagesFrom.add(from);
    return network.future;
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 30));

List<String> _ids(ChatController c) => c.events.map((e) => e.id).toList();

BCMessagesResult _cached(List<String> ids) =>
    BCMessagesResult([for (final i in ids) _ev(i)], fromCache: true);

BCMessagesResult _net(List<String> ids, {String end = 'tok'}) =>
    BCMessagesResult([for (final i in ids) _ev(i)], end: end);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeBackend backend;
  late ChatController ctrl;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ChatController.prefsProvider = SharedPreferences.getInstance;
    backend = _FakeBackend();
    BareChatBackend.injectTestBackend(backend);
    ctrl = ChatController(_roomId, BareChatBackend());
  });
  tearDown(() {
    ChatController.prefsProvider = SharedPreferences.getInstance;
    BareChatBackend.resetBackend();
  });

  // covers: REQ-CHAT-078
  test('cache first, then network replaces it in place', () async {
    final load = ctrl.loadMessages();
    backend.cache.complete(_cached([r'$c2', r'$c1']));
    await _settle();
    expect(_ids(ctrl), [r'$c2', r'$c1']);
    expect(ctrl.loading, isFalse);
    expect(ctrl.nextToken, isNull);
    expect(ctrl.showingCachedMessages, isFalse);
    expect(ctrl.loadError, isNull);

    backend.network.complete(_net([r'$n3', r'$n2', r'$n1'], end: 'tok'));
    await load;
    expect(_ids(ctrl), [r'$n3', r'$n2', r'$n1']);
    expect(ctrl.nextToken, 'tok');
    expect(ctrl.showingCachedMessages, isFalse);
    expect(backend.getMessagesFrom, [null]);
    ctrl.dispose();
  });

  // covers: REQ-CHAT-078
  test('late cache result after the network page is ignored', () async {
    final load = ctrl.loadMessages();
    backend.network.complete(_net([r'$n2', r'$n1']));
    await load;
    backend.cache.complete(_cached([r'$c1']));
    await _settle();
    expect(_ids(ctrl), [r'$n2', r'$n1']);
    expect(ctrl.nextToken, 'tok');
    ctrl.dispose();
  });

  // covers: REQ-CHAT-078
  test('network failure after the cache keeps the cache and flags it',
      () async {
    final load = ctrl.loadMessages();
    backend.cache.complete(_cached([r'$c1']));
    await _settle();
    backend.network.completeError(Exception('offline'));
    await load;
    expect(_ids(ctrl), [r'$c1']);
    expect(ctrl.showingCachedMessages, isTrue);
    expect(ctrl.loadError, isNotNull);
    expect(ctrl.loading, isFalse);
    ctrl.dispose();
  });

  // covers: REQ-CHAT-078
  test('network failure with nothing cached behaves as before', () async {
    final load = ctrl.loadMessages();
    backend.cache.complete(null);
    await _settle();
    backend.network.completeError(Exception('offline'));
    await load;
    expect(ctrl.events, isEmpty);
    expect(ctrl.showingCachedMessages, isFalse);
    expect(ctrl.loadError, isNotNull);
    ctrl.dispose();
  });

  // covers: REQ-CHAT-078
  test('null cache keeps loading until the network answers', () async {
    final load = ctrl.loadMessages();
    backend.cache.complete(null);
    await _settle();
    expect(ctrl.loading, isTrue);
    expect(ctrl.events, isEmpty);
    backend.network.complete(_net([r'$n1']));
    await load;
    expect(ctrl.loading, isFalse);
    expect(_ids(ctrl), [r'$n1']);
    ctrl.dispose();
  });

  // covers: REQ-CHAT-078
  test('reaction store that never answers does not delay the first paint',
      () async {
    ChatController.prefsProvider = () => Completer<SharedPreferences>().future;
    final silent = ChatController('!silent:localhost', BareChatBackend());
    final load = silent.loadMessages();
    final watch = Stopwatch()..start();
    backend.cache.complete(_cached([r'$c1']));
    await _settle();
    expect(_ids(silent), [r'$c1']);
    expect(silent.loading, isFalse);
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    backend.network.complete(_net([r'$n1']));
    await load;
    expect(_ids(silent), [r'$n1']);
    silent.dispose();
    ctrl.dispose();
  });

  // covers: REQ-CHAT-078
  test('disposed mid-load does not throw', () async {
    final load = ctrl.loadMessages();
    await _settle();
    ctrl.dispose();
    backend.cache.complete(_cached([r'$c1']));
    backend.network.complete(_net([r'$n1']));
    await load;
    await _settle();
    expect(ctrl.events, isEmpty);
  });

  // covers: REQ-CHAT-025
  test('in-flight sending temp survives wholesale loadMessages (both phases)',
      () async {
    final load = ctrl.loadMessages();
    // Simulate an own send in flight while the initial load is pending.
    ctrl.events = [
      BCEvent(
        'temp-1-100',
        senderId: '@me:localhost',
        body: 'hello',
        messageType: 'm.text',
        eventType: 'm.room.message',
        status: BCEventStatus.sending,
        originServerTs: 100,
      ),
    ];

    // Cached page (wholesale replace) must not drop the in-flight bubble.
    backend.cache.complete(_cached([r'$c2', r'$c1']));
    await _settle();
    expect(_ids(ctrl), contains('temp-1-100'),
        reason: 'sending temp must survive cached wholesale replace');
    expect(_ids(ctrl), contains(r'$c2'));
    expect(ctrl.loading, isFalse);

    // Network page (second wholesale replace) must not drop it either.
    backend.network.complete(_net([r'$n2', r'$n1'], end: 'tok'));
    await load;
    expect(_ids(ctrl), contains('temp-1-100'),
        reason: 'sending temp must survive network wholesale replace');
    expect(_ids(ctrl), contains(r'$n2'));
    expect(_ids(ctrl).where((id) => id == 'temp-1-100').length, 1,
        reason: 'no duplicate of the in-flight temp');
    ctrl.dispose();
  });
}
