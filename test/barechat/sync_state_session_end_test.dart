// The core's sync state ends the session: a backend with only the startup
// progress reader (no per-handle flag) reporting session_ended makes
// SyncUseCase stop and emit onSessionEnded; error or idle does not.


import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/startup_progress.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements MatrixBackend, StartupProgressSource {
  _FakeBackend(this.syncState);
  String syncState;
  @override
  Future<BCStartupProgress> readStartupProgress() async =>
      BCStartupProgress('ready', 0, 0, syncState, syncState == 'error' ? 'boom' : '');
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('core sync_state session_ended makes SyncUseCase emit onSessionEnded', (tester) async {
    final uc = SyncUseCase(_FakeBackend('session_ended'));
    var fired = 0;
    uc.onSessionEnded.listen((_) => fired++);
    final ended = uc.onSessionEnded.first.timeout(const Duration(seconds: 5));
    uc.start();
    // the first poll fires after 1 s; the bound below is the old timeout
    await tester.pump(const Duration(seconds: 5));
    await ended;
    await tester.pump(const Duration(milliseconds: 50));
    expect(fired, 1);
    uc.stop();
  });

  testWidgets('core sync_state error does not end the session', (tester) async {
    final uc = SyncUseCase(_FakeBackend('error'));
    var fired = 0;
    uc.onSessionEnded.listen((_) => fired++);
    uc.start();
    await tester.pump(const Duration(milliseconds: 2500));
    uc.stop();
    expect(fired, 0);
  });

  test('fromJson reads sync_state and sync_error; missing fields mean idle', () {
    final p = BCStartupProgress.fromJson(
        {'stage': 'ready', 'sync_state': 'error', 'sync_error': 'boom'});
    expect((p.syncState, p.syncError), ('error', 'boom'));
    final q = BCStartupProgress.fromJson({'stage': 'ready'});
    expect((q.syncState, q.syncError), ('idle', ''));
  });
}
