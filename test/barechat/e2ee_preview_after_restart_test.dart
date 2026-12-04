// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_E2EE_PREVIEW_RESTART
// purpose: after a restart an encrypted room's list preview is its last message.
// input: a fake backend serving a room with no latest event plus one stored message.
// output: the store's preview event carries that message.
// sideEffects: none.
// END_E2EE_PREVIEW_RESTART
//
// After a restart an encrypted room comes back from the local store with no
// latest event; the room list must still show its last message.
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ColdBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom.fromJson({'id': '!e:s', 'is_encrypted': true, 'membership': 'join'}),
  ];
  @override
  Future<BCMessagesResult> getMessages(String roomId,
      {String? from, int limit = 30}) async => BCMessagesResult([
    BCEvent.fromJson({
      'id': r'$1',
      'sender_id': '@bob:s',
      'event_type': 'm.room.message',
      'content': {'body': 'last words', 'msgtype': 'm.text'},
      'body': 'last words',
      'origin_server_ts': 1700000000000,
    }),
  ]);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('cold-loaded encrypted room gets its last message as preview', (tester) async {
    final uc = SyncUseCase(_ColdBackend());
    uc.start();
    await tester.pump(const Duration(milliseconds: 300));
    expect(uc.store.byId('!e:s')!.latestEvent?.body, 'last words');
    uc.stop();
  });

  test('an empty batch entry does not erase a known preview', () {
    final s = RoomStore();
    s.merge([
      BCRoom.fromJson({
        'id': '!a:s',
        'latest_event': {'id': r'$1', 'body': 'x'},
        'latest_event_time': 5,
      }),
    ]);
    s.merge([BCRoom.fromJson({'id': '!a:s'})]);
    expect(s.byId('!a:s')!.latestEvent?.body, 'x');
  });
}
