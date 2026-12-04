// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-079: the sync tick's auto-accept joins of one batch run
// concurrently (before the merge, REQ-ROOM-032), and redaction notification
// work never delays the merge and emit.
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  final List<BCSyncResult?> polls;
  int _i = 0;
  final List<String> joinStarted = [];
  final Map<String, Completer<void>> joinGate = {};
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
  Future<void> joinRoom(String roomId, {List<String> via = const []}) {
    joinStarted.add(roomId);
    return (joinGate[roomId] = Completer<void>()).future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HeldRedactionUseCase extends SyncUseCase {
  final Completer<void> gate = Completer<void>();
  final List<String> handled = [];
  _HeldRedactionUseCase(super.backend);

  @override
  Future<bool> handleRedaction(BCRoom room, String redactedEventId) async {
    handled.add(redactedEventId);
    await gate.future;
    return true;
  }
}

Future<void> _until(bool Function() cond) async {
  final end = DateTime.now().add(const Duration(seconds: 3));
  while (!cond() && DateTime.now().isBefore(end)) {
    await Future.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() async {
    await AppState().setBool(SettingKeys.autoAcceptInvites, false);
  });

  test('two invites: both joins start before either completes; merge waits for them', () async {
    await AppState().setBool(SettingKeys.autoAcceptInvites, true);
    final backend = _Backend([
      BCSyncResult('b1', rooms: [
        BCRoom('!i1:localhost', membership: BCMembership.invite),
        BCRoom('!i2:localhost', membership: BCMembership.invite),
      ]),
    ]);
    final u = SyncUseCase(backend);
    var emitted = false;
    final sub = u.onSync.listen((_) => emitted = true);
    u.start();
    await _until(() => backend.joinStarted.length == 2);
    expect(backend.joinStarted, unorderedEquals(['!i1:localhost', '!i2:localhost']),
        reason: 'the second join must not wait for the first');
    await Future.delayed(const Duration(milliseconds: 50));
    expect(emitted, isFalse, reason: 'REQ-ROOM-032: merge still follows the joins');
    for (final c in backend.joinGate.values) {
      c.complete();
    }
    await _until(() => emitted);
    expect(emitted, isTrue);
    u.stop();
    await sub.cancel();
    await Future.delayed(const Duration(milliseconds: 1100));
  });

  test('a held redaction notification does not delay the merge and emit', () async {
    final redaction = BCEvent('\$red',
        senderId: '@a:localhost',
        eventType: 'm.room.redaction',
        content: {'redacts': '\$old'},
        originServerTs: 2);
    final backend = _Backend([
      BCSyncResult('b1', rooms: [
        BCRoom('!j:localhost',
            membership: BCMembership.join,
            latestEvent: redaction,
            latestEventTime: 2,
            newEvents: [redaction]),
      ]),
    ]);
    final u = _HeldRedactionUseCase(backend);
    BCSyncResult? got;
    final sub = u.onSync.listen((r) => got ??= r);
    u.start();
    await _until(() => got != null);
    expect(got, isNotNull, reason: 'emit must not wait for handleRedaction');
    expect(u.store.byId('!j:localhost'), isNotNull);
    await _until(() => u.handled.isNotEmpty);
    expect(u.handled, ['\$old'], reason: 'redaction work still runs, after the emit');
    u.gate.complete();
    u.stop();
    await sub.cancel();
    await Future.delayed(const Duration(milliseconds: 1100));
  });
}
