// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DownBackend implements MatrixBackend {
  int syncStarts = 0;
  int polls = 0;

  @override
  Future<void> syncStart({String? since}) async => syncStarts++;

  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    throw Exception('connection reset');
  }

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('persistent sync errors restart the native loop so its own 60 s '
      'backoff cannot outlast the network outage', (tester) async {
    final backend = _DownBackend();
    final useCase = SyncUseCase(backend);
    useCase.start();
    // polls fail at ~1 s and ~4 s; the second consecutive error must restart.
    await tester.pump(const Duration(milliseconds: 4800));
    expect(backend.polls, greaterThanOrEqualTo(2));
    expect(backend.syncStarts, greaterThanOrEqualTo(2),
        reason: 'start() is one; a restart after repeated errors is another');
    useCase.stop();
  });
}
