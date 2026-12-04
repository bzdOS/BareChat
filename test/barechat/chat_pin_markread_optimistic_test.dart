// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-083: pinning shows in pinnedEventIds before the server answers;
// a failed request puts the previous state back.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!pinopt:localhost';
const _ev = r'$e1';

class _FakeBackend implements MatrixBackend {
  Completer<void>? pinGate;
  Object? failWith;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> pinEvent(String roomId, String eventId) async {
    if (failWith != null) throw failWith!;
    if (pinGate != null) await pinGate!.future;
  }

  @override
  Future<void> unpinEvent(String roomId, String eventId) async {
    if (failWith != null) throw failWith!;
    if (pinGate != null) await pinGate!.future;
  }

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

  test('pin is in pinnedEventIds while the server call is pending', () async {
    final b = _FakeBackend()..pinGate = Completer<void>();
    final c = make(b);
    var notified = 0;
    c.addListener(() => notified++);
    final result = c.togglePin(_ev);
    await Future<void>.delayed(Duration.zero);
    expect(c.pinnedEventIds, [_ev]);
    expect(notified, greaterThan(0));
    b.pinGate!.complete();
    expect(await result, isTrue);
    expect(c.pinnedEventIds, [_ev]);
    c.dispose();
  });

  test('unpin shows at once too', () async {
    final b = _FakeBackend();
    final c = make(b);
    await c.togglePin(_ev);
    b.pinGate = Completer<void>();
    final result = c.togglePin(_ev);
    await Future<void>.delayed(Duration.zero);
    expect(c.pinnedEventIds, isEmpty);
    b.pinGate!.complete();
    expect(await result, isFalse);
    c.dispose();
  });

  test('a failed pin reverts and rethrows', () async {
    final b = _FakeBackend()..failWith = StateError('no');
    final c = make(b);
    await expectLater(c.togglePin(_ev), throwsA(isA<StateError>()));
    expect(c.pinnedEventIds, isEmpty);
    c.dispose();
  });

  test('a failed unpin brings the pin back', () async {
    final b = _FakeBackend();
    final c = make(b);
    await c.togglePin(_ev);
    b.failWith = StateError('no');
    await expectLater(c.togglePin(_ev), throwsA(isA<StateError>()));
    expect(c.pinnedEventIds, [_ev]);
    c.dispose();
  });
}
