// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// A stream of messages must not rewrite the preferences file once per message:
// on desktop that write happens on the UI thread.
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _key = 'flutter.known_latest_notified_events';

class _Store extends InMemorySharedPreferencesStore {
  _Store() : super.empty();
  int writes = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    if (key == _key) writes++;
    return super.setValue(valueType, key, value);
  }
}

class _Backend implements MatrixBackend, SyncWakeSource {
  final List<BCSyncResult> queued = [];
  void Function()? wake;

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async =>
      queued.isEmpty ? null : queued.removeAt(0);

  @override
  void setSyncWakeListener(void Function()? onWake) => wake = onWake;

  @override
  bool get syncWakeSupported => true;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An own message: recorded as seen, raises no notification.
BCSyncResult _batch(int n) => BCSyncResult(
  'b$n',
  rooms: [
    BCRoom(
      '!a:l',
      name: 'a',
      latestEvent: BCEvent(
        'e$n',
        senderId: '@me:localhost',
        body: '$n',
        eventType: 'm.room.message',
      ),
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a burst writes the seen-events cache once, then what is left', () async {
    final store = _Store();
    SharedPreferencesStorePlatform.instance = store;
    final backend = _Backend();
    final uc = SyncUseCase(backend)..start();
    for (var n = 0; n < 20; n++) {
      backend.queued.add(_batch(n));
      backend.wake!();
      await pumpEventQueue();
    }
    expect(uc.knownLatestEventsForTest['!a:l'], 'e19');
    expect(store.writes, 1);

    uc.stop();
    await pumpEventQueue();
    expect(store.writes, 2);
    expect((await store.getAll())[_key], contains('e19'));
  });
}
