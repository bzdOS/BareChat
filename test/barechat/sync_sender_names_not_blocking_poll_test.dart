// Resolving chat-list sender display names must never block the sync poll:
// getMembers that never completes may not stop a batch reaching the store or
// the next poll from running.
import 'dart:async';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  int polls = 0;
  int getMembersCalls = 0;
  final never = Completer<List<BCUser>>();

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    if (polls == 1) {
      return BCSyncResult('b1', rooms: [
        BCRoom('!g:x',
            membership: BCMembership.join,
            latestEvent: BCEvent('\$m', senderId: '@ilya:x', body: 'hi'),
            latestEventTime: 1000),
      ]);
    }
    return BCSyncResult('b$polls', rooms: const []);
  }

  @override
  Future<List<BCUser>> getMembers(String roomId) {
    getMembersCalls++;
    return never.future;
  }

  @override
  String? get userId => '@me:x';

  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a never-completing getMembers does not stall the poll loop', () {
    fakeAsync((async) {
      final backend = _Backend();
      final uc = SyncUseCase(backend);
      final batches = <String>[];
      final sub = uc.onSync.listen((r) => batches.add(r.nextBatch));
      uc.start();
      async.elapse(const Duration(seconds: 4));
      uc.stop();
      sub.cancel();
      async.flushMicrotasks();
      expect(uc.store.byId('!g:x'), isNotNull, reason: 'batch 1 reached store');
      expect(batches, contains('b1'));
      expect(backend.polls, greaterThan(1), reason: 'next poll still happened');
      expect(backend.getMembersCalls, 1);
    });
  });
}
