// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Pinning a message flips the local state as soon as the server acknowledges
// it, even though the synced room state (which feeds the pinned list) only
// echoes the change on a later sync: a second toggle must unpin, and a room
// re-read before the echo must not undo the change. A failed request leaves
// the state unchanged.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!pin:localhost';
const _ev = r'$e1';

class _FakeBackend implements MatrixBackend {
  final List<String> calls = [];
  bool failNext = false;

  /// What the synced room state reports; never changes (no sync arrives).
  List<String> syncedPins = [];

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> pinEvent(String roomId, String eventId) async {
    calls.add('pin');
    if (failNext) throw StateError('server said no');
  }

  @override
  Future<void> unpinEvent(String roomId, String eventId) async {
    calls.add('unpin');
    if (failNext) throw StateError('server said no');
  }

  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'r', pinnedEventIds: syncedPins);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  ChatController make(_FakeBackend b) {
    BareChatBackend.injectTestBackend(b);
    return ChatController(_roomId, BareChatBackend());
  }

  test('second toggle after an acked pin unpins, no sync in between', () async {
    final b = _FakeBackend();
    final c = make(b);
    expect(await c.togglePin(_ev), isTrue);
    expect(c.pinnedEventIds, [_ev]);
    expect(await c.togglePin(_ev), isFalse);
    expect(c.pinnedEventIds, isEmpty);
    expect(b.calls, ['pin', 'unpin']);
    c.dispose();
  });

  test('room re-read before the sync echo does not undo the pin', () async {
    final b = _FakeBackend();
    final c = make(b);
    await c.togglePin(_ev);
    await c.loadRoomInfo(); // synced state still has no pin
    expect(c.pinnedEventIds, [_ev]);
    expect(await c.togglePin(_ev), isFalse);
    expect(b.calls, ['pin', 'unpin']);
    // The echo arrives: synced list agrees, overlay is dropped.
    b.syncedPins = [];
    await c.loadRoomInfo();
    expect(c.pinnedEventIds, isEmpty);
    c.dispose();
  });

  test('failed request leaves the state unchanged and throws', () async {
    final b = _FakeBackend()..failNext = true;
    final c = make(b);
    await expectLater(c.togglePin(_ev), throwsA(isA<StateError>()));
    expect(c.pinnedEventIds, isEmpty);
    b.failNext = false;
    expect(await c.togglePin(_ev), isTrue); // still a pin, not an unpin
    expect(b.calls, ['pin', 'pin']);
    c.dispose();
  });
}
