// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Closing a room while a header read, a pin, a search, a reaction or the join
// of a replacement room is still in flight must not touch the disposed
// controller: no state change, no further backend calls, no FlutterError.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!dispose:localhost';

class _FakeBackend implements MatrixBackend {
  final readUpTo = Completer<Map<String, dynamic>>();
  final room = Completer<BCRoom?>();
  final roomPack = Completer<String?>();
  final userPack = Completer<String?>();
  final ignored = Completer<List<String>>();
  final join = Completer<void>();
  final pin = Completer<void>();
  final reaction = Completer<void>();
  final encryptionState = Completer<String?>();
  final tombstoneState = Completer<String?>();
  final stateCalls = <String>[];

  @override
  String? get userId => '@me:localhost';

  List<BCRoom> get rooms => const [];

  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) => readUpTo.future;

  @override
  Future<BCRoom?> getRoom(String roomId) => room.future;

  @override
  Future<String?> getRoomImagePack(String roomId) async => '{}';

  @override
  Future<String?> getUserImagePack() => userPack.future;

  @override
  Future<List<String>> getIgnoredUsers() => ignored.future;

  @override
  Future<void> joinRoom(String roomId, {List<String> via = const []}) =>
      join.future;

  @override
  Future<void> pinEvent(String roomId, String eventId) => pin.future;

  @override
  Future<void> sendReaction(String roomId, String eventId, String reaction) =>
      this.reaction.future;

  @override
  Future<String?> getStateEvent(String roomId, String eventType) {
    stateCalls.add(eventType);
    return eventType == 'm.room.encryption'
        ? encryptionState.future
        : tombstoneState.future;
  }

  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 30));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeBackend backend;
  late ChatController ctrl;
  late int notified;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = _FakeBackend();
    BareChatBackend.injectTestBackend(backend);
    ctrl = ChatController(_roomId, BareChatBackend());
    notified = 0;
    ctrl.addListener(() => notified++);
  });
  tearDown(BareChatBackend.resetBackend);

  // Runs [start], disposes the controller while its backend call is pending,
  // lets [release] complete the call, and requires the future to finish
  // without any error.
  Future<void> closedWhilePending<T>(
    Future<T> Function() start,
    void Function() release,
  ) async {
    final running = start();
    await _settle();
    final before = notified;
    ctrl.dispose();
    release();
    await running;
    await _settle();
    expect(notified, before);
  }

  // covers: REQ-CHAT-074
  test('refreshReadUpTo: no state change after dispose', () async {
    await closedWhilePending(
      ctrl.refreshReadUpTo,
      () => backend.readUpTo.complete({'read_up_to_event_id': r'$e1'}),
    );
    expect(ctrl.readUpToEventId, isNull);
  });

  // covers: REQ-CHAT-074
  test('loadPowerLevels: no state change after dispose', () async {
    await closedWhilePending(
      ctrl.loadPowerLevels,
      () => backend.room.complete(null),
    );
    expect(ctrl.powerLevelsLoaded, isFalse);
  });

  // covers: REQ-CHAT-074
  test('loadCustomEmoji: no state change after dispose', () async {
    await closedWhilePending(
      ctrl.loadCustomEmoji,
      () => backend.userPack.complete('{"smile":{"url":"mxc://x/y"}}'),
    );
    expect(ctrl.customEmoji, isEmpty);
  });

  // covers: REQ-CHAT-074
  test('loadIgnoredUsers: no state change after dispose', () async {
    await closedWhilePending(
      ctrl.loadIgnoredUsers,
      () => backend.ignored.complete(['@bad:localhost']),
    );
    expect(ctrl.ignoredUserIds, isEmpty);
  });

  // covers: REQ-CHAT-074
  test('loadRoomInfo: state read pending at dispose ends the whole chain',
      () async {
    backend.room.complete(null);
    List<String>? callsAtDispose;
    await closedWhilePending(
      ctrl.loadRoomInfo,
      () {
        callsAtDispose = List.of(backend.stateCalls);
        // The follow-up reads start together with the header, so they are
        // pending too: let every one of them answer after the dispose.
        backend.encryptionState.complete('{"algorithm":"m.megolm"}');
        backend.tombstoneState.complete(null);
        backend.userPack.complete('{}');
        backend.ignored.complete(const []);
      },
    );
    expect(ctrl.isEncrypted, isFalse);
    // No state read starts after the dispose.
    expect(backend.stateCalls, callsAtDispose);
  });

  // covers: REQ-CHAT-074
  test('tombstone read: no state change after dispose', () async {
    backend.room.complete(null);
    backend.encryptionState.complete('{"algorithm":"m.megolm"}');
    await closedWhilePending(
      ctrl.loadRoomInfo,
      () {
        backend.tombstoneState.complete('{"replacement_room":"!new:x"}');
        backend.userPack.complete('{}');
        backend.ignored.complete(const []);
      },
    );
    expect(ctrl.tombstoneReplacementRoomId, isNull);
  });

  // covers: REQ-CHAT-074
  test('followRoomUpgrade: join of the replacement room finishing after '
      'dispose returns no target', () async {
    ctrl.tombstoneReplacementRoomId = '!new:localhost';
    String? target = 'unset';
    await closedWhilePending(
      () async => target = await ctrl.followRoomUpgrade(),
      backend.join.complete,
    );
    expect(target, isNull);
  });

  // covers: REQ-CHAT-074
  test('togglePin: answer after dispose causes no notify and no throw',
      () async {
    // The pin shows at once (before the dispose); the server's answer
    // arriving later must change and notify nothing.
    await closedWhilePending(
      () => ctrl.togglePin(r'$e1'),
      backend.pin.complete,
    );
  });

  // covers: REQ-CHAT-074, REQ-CHAT-083
  test('togglePin: failure after dispose causes no notify, error is rethrown',
      () async {
    Object? error;
    List<String>? pinsAtDispose;
    await closedWhilePending(
      () => ctrl.togglePin(r'$e1').catchError((Object e) {
        error = e;
        return false;
      }),
      () {
        pinsAtDispose = ctrl.pinnedEventIds;
        backend.pin.completeError(StateError('offline'));
      },
    );
    expect(error, isA<StateError>());
    // The revert is part of the live screen: after dispose nothing is touched.
    expect(ctrl.pinnedEventIds, same(pinsAtDispose));
  });

  // covers: REQ-CHAT-074
  test('sendReaction: failing after dispose does not throw', () async {
    ctrl.events = [
      BCEvent(
        r'$e1',
        senderId: '@bob:localhost',
        body: 'hi',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: 1700000000000,
      ),
    ];
    await closedWhilePending(
      () => ctrl.sendReaction(r'$e1', '+'),
      () => backend.reaction.completeError(StateError('offline')),
    );
  });
}
