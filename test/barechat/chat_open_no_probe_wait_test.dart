// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-082: the chat header paints without waiting for the encryption
// state probe, and the follow-up reads of loadRoomInfo run together.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!probe:localhost';

class _FakeBackend implements MatrixBackend {
  final encryption = Completer<String?>();
  final tombstone = Completer<String?>();
  final calls = <String>[];

  @override
  String? get userId => '@me:localhost';

  List<BCRoom> get rooms => const [];

  @override
  Future<BCRoom?> getRoom(String roomId) async {
    calls.add('getRoom');
    return BCRoom(
      roomId,
      name: 'Probe room',
      topic: 'T',
      pinnedEventIds: const [r'$p1'],
      encryptionReported: false,
    );
  }

  @override
  Future<String?> getStateEvent(String roomId, String eventType) {
    calls.add('state:$eventType');
    return eventType == 'm.room.encryption'
        ? encryption.future
        : tombstone.future;
  }

  @override
  Future<String?> getRoomImagePack(String roomId) async {
    calls.add('roomPack');
    return '{}';
  }

  @override
  Future<String?> getUserImagePack() async => '{}';

  @override
  Future<List<String>> getIgnoredUsers() async {
    calls.add('ignored');
    return const [];
  }

  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  test('header notifies before the encryption probe answers, then again',
      () async {
    final b = _FakeBackend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    final namesAtNotify = <String?>[];
    final pinsAtNotify = <List<String>>[];
    c.addListener(() {
      namesAtNotify.add(c.roomName);
      pinsAtNotify.add(c.pinnedEventIds);
    });
    final loading = c.loadRoomInfo();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(b.calls, contains('state:m.room.encryption'));
    expect(b.encryption.isCompleted, isFalse);
    expect(namesAtNotify, isNotEmpty);
    expect(namesAtNotify.first, 'Probe room');
    // The notify that carries the pins is the header's first paint.
    expect(pinsAtNotify.any((p) => p.contains(r'$p1')), isTrue);
    expect(c.isEncrypted, isFalse);

    final before = namesAtNotify.length;
    b.encryption.complete('{"algorithm":"m.megolm.v1.aes-sha2"}');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(c.isEncrypted, isTrue);
    expect(c.encryptionKnown, isTrue);
    expect(namesAtNotify.length, greaterThan(before));
    b.tombstone.complete(null);
    await loading;
    c.dispose();
  });

  test('follow-up reads start although the tombstone read never answers',
      () async {
    final b = _FakeBackend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    final loading = c.loadRoomInfo();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(b.tombstone.isCompleted, isFalse);
    expect(b.calls, contains('state:m.room.tombstone'));
    expect(b.calls, contains('roomPack'));
    expect(b.calls, contains('ignored'));
    expect(c.powerLevelsLoaded, isTrue);
    b.encryption.complete(null);
    b.tombstone.complete(null);
    await loading;
    c.dispose();
  });
}
