// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A user joins an encrypted room by invite and opens the chat while the sync
// is running. The room's encryption state reaches the open chat by two ways:
// the controller's own open-time reads (room list entry, state probe) and the
// sync ticks that follow. Every ordering of the two must end with the chat
// encrypted. Driven through the live sync path (syncPoll -> SyncUseCase ->
// RoomStore -> ChatController.onSync).
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = '!j:localhost';

class _Backend implements MatrixBackend {
  final List<BCSyncResult> queue = [];
  Completer<String?>? probeGate;
  String? probeAnswer;
  int probes = 0;

  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async =>
      queue.isEmpty ? null : queue.removeAt(0);
  @override
  Future<BCMessagesResult> getMessages(String roomId,
          {String? from, int limit = 30}) async =>
      BCMessagesResult(<BCEvent>[], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async {
    if (eventType != 'm.room.encryption') return null;
    probes++;
    final gate = probeGate;
    if (gate != null) return gate.future;
    return probeAnswer;
  }

  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _tick({bool? encrypted, int members = 1}) =>
    BCSyncResult('b', rooms: [
      BCRoom.fromJson({
        'id': _id,
        'name': 'R',
        'membership': 'join',
        'member_count': members,
        'is_encrypted': ?encrypted,
      }),
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Backend backend;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() {
    backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(() {
    BareChatBackend().stopSync();
    BareChatBackend.resetBackend();
  });

  Future<void> settle(WidgetTester tester, [int n = 15]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  const enc = '{"algorithm":"m.megolm.v1.aes-sha2"}';
  const plain = '{"unencrypted":true}';

  // name, probe answer (null = no answer), ticks fed BEFORE the open,
  // ticks fed AFTER the open, whether the probe stays pending until the end.
  Future<ChatController> scenario(
    WidgetTester tester, {
    String? probe,
    List<BCSyncResult> before = const [],
    List<BCSyncResult> after = const [],
    bool probePending = false,
    String? lateProbe,
  }) async {
    backend.probeAnswer = probe;
    await BareChatBackend().startSync();
    backend.queue.addAll(before);
    await settle(tester);
    if (probePending) backend.probeGate = Completer<String?>();
    final c = ChatController(_id, BareChatBackend());
    await tester.runAsync(c.loadRoomInfo);
    await settle(tester);
    backend.queue.addAll(after);
    for (var i = 0; i < 100 && backend.queue.isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(backend.queue, isEmpty, reason: 'every tick was consumed');
    await settle(tester);
    if (probePending) {
      backend.probeGate!.complete(lateProbe);
      await settle(tester);
    }
    BareChatBackend().stopSync();
    await settle(tester, 3);
    return c;
  }

  testWidgets('V1 open, probe unknown, later tick says encrypted', (t) async {
    final c = await scenario(t, after: [_tick(), _tick(encrypted: true)]);
    expect(c.isEncrypted, isTrue);
    c.dispose();
  });
  testWidgets('V2 open, probe says plain, later tick says encrypted', (t) async {
    final c = await scenario(t, probe: plain, after: [_tick(encrypted: true)]);
    expect(c.isEncrypted, isTrue);
    c.dispose();
  });
  testWidgets('V3 probe pending, tick encrypted, probe then says plain',
      (t) async {
    final c = await scenario(t,
        probePending: true, lateProbe: plain, after: [_tick(encrypted: true)]);
    expect(c.isEncrypted, isTrue);
    c.dispose();
  });
  testWidgets('V4 tick encrypted in the store before the open', (t) async {
    final c = await scenario(t, before: [_tick(encrypted: true)]);
    expect(c.isEncrypted, isTrue);
    c.dispose();
  });
  testWidgets('V5 tick without the field before the open, probe says enc',
      (t) async {
    final c = await scenario(t, probe: enc, before: [_tick()]);
    expect(c.isEncrypted, isTrue);
    c.dispose();
  });
  testWidgets('V6 tick plain (false) before the open, tick true after',
      (t) async {
    final c = await scenario(t,
        before: [_tick(encrypted: false)], after: [_tick(encrypted: true)]);
    expect(c.isEncrypted, isTrue);
    c.dispose();
  });
  testWidgets('V7 probe unknown at open, probe answer enc arrives late',
      (t) async {
    final c = await scenario(t, probePending: true, lateProbe: enc);
    expect(c.isEncrypted, isTrue);
    c.dispose();
  });
}
