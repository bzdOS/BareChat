// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A backend whose network is "down" (every poll throws) until [down] is
/// cleared, like the sockets Android leaves dead after a background freeze.
class _FlakyBackend implements MatrixBackend {
  bool down = true;
  int syncStarts = 0;
  int polls = 0;

  @override
  Future<void> syncStart({String? since}) async => syncStarts++;

  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    if (down) throw Exception('connection reset');
    return BCSyncResult('s$polls', rooms: const []);
  }

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _lifecycle(AppLifecycleState state) async {
  final data = const StringCodec().encodeMessage(
    'AppLifecycleState.${state.name}',
  );
  await TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage('flutter/lifecycle', data, (_) {});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('returning to the foreground restarts sync now, not after the backoff',
      (tester) async {
    final backend = _FlakyBackend();
    final useCase = SyncUseCase(backend);
    var syncs = 0;
    useCase.onSync.listen((_) => syncs++);

    useCase.start();
    // First poll fires after 1 s and fails; the next one is then 3 s away.
    await tester.pump(const Duration(milliseconds: 1300));
    expect(backend.polls, 1, reason: 'precondition: one failed poll so far');
    expect(syncs, 0);
    expect(backend.syncStarts, 1);

    backend.down = false; // the network is fine when the app comes back
    await _lifecycle(AppLifecycleState.paused);
    await _lifecycle(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 400));

    expect(backend.syncStarts, 2,
        reason: 'the native loop must be restarted on resume');
    expect(syncs, greaterThan(0),
        reason: 'a sync result must land long before the 3 s backoff elapses');
    useCase.stop();
  });

  testWidgets('a stopped sync does not react to resume', (tester) async {
    final backend = _FlakyBackend();
    final useCase = SyncUseCase(backend);
    useCase.start();
    useCase.stop();
    await _lifecycle(AppLifecycleState.paused);
    await _lifecycle(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.syncStarts, 1);
  });
}
