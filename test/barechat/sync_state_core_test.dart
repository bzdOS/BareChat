// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Sync status and session end are the core's: SyncUseCase.hasSynced and the
// session-ended stream follow the core's sync state, read after each poll.

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_core_state.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ScriptedCoreBackend implements MatrixBackend, SyncStateSource {
  /// What the core reports next; a test changes it between polls.
  BCSyncState state = BCSyncState.fromJson({'phase': 'connecting'});

  /// What syncPoll returns; non-empty nextBatch looks like a server answer.
  BCSyncResult? pollResult;

  @override
  Future<BCSyncState> readSyncState() async => state;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => pollResult;
  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('hasSynced flips only when the core reports a success', (tester) async {
    final b = _ScriptedCoreBackend();
    final uc = SyncUseCase(b);
    expect(uc.hasSynced, isFalse);
    uc.start();

    // A poll result that looks like a server answer, while the core reports
    // no success: Dart must not decide it is synced.
    b.pollResult = BCSyncResult('s1', rooms: const []);
    await tester.pump(const Duration(seconds: 2));
    expect(uc.hasSynced, isFalse);

    // The core reports failing (still no success).
    b.state = BCSyncState.fromJson(
        {'phase': 'failing', 'last_error_kind': 'network', 'consecutive_failures': 2});
    await tester.pump(const Duration(seconds: 2));
    expect(uc.hasSynced, isFalse);

    // The core reports a success, with an empty poll (no batch at all).
    b.pollResult = null;
    b.state = BCSyncState.fromJson({'phase': 'synced', 'last_ok_ms': 1700000000000});
    await tester.pump(const Duration(seconds: 2));
    expect(uc.hasSynced, isTrue);
    uc.stop();
  });

  testWidgets('session-ended stream fires once on the core session_ended', (tester) async {
    final b = _ScriptedCoreBackend();
    final uc = SyncUseCase(b);
    var fired = 0;
    uc.onSessionEnded.listen((_) => fired++);
    uc.start();
    await tester.pump(const Duration(seconds: 2));
    expect(fired, 0);

    b.state = BCSyncState.fromJson(
        {'phase': 'failing', 'last_error_kind': 'auth', 'session_ended': true});
    await tester.pump(const Duration(seconds: 3));
    expect(fired, 1);
    // Later polls (the use case stopped itself) must not fire again.
    await tester.pump(const Duration(seconds: 5));
    expect(fired, 1);
    uc.stop();
  });

  test('BCSyncState.fromJson reads every field; missing fields mean idle', () {
    final s = BCSyncState.fromJson({
      'phase': 'failing',
      'last_ok_ms': 5,
      'last_error_kind': 'server',
      'consecutive_failures': 3,
      'session_ended': false,
    });
    expect((s.phase, s.lastOkMs, s.lastErrorKind, s.consecutiveFailures, s.sessionEnded),
        ('failing', 5, 'server', 3, false));
    final q = BCSyncState.fromJson({});
    expect((q.phase, q.hasSynced, q.sessionEnded), ('idle', false, false));
  });
}
