// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A room or space just created is in the room list without waiting for sync,
// and the sync batch that brings it later does not add a second entry.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    BareChatBackend.enableTestMode();
    mock = MockMatrixBackend()..fakeLogin('alice', 'https://example.org');
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
  });

  test('a created room is listed at once', () async {
    when(
      () => mock.createRoom(
        name: any(named: 'name'),
        topic: any(named: 'topic'),
        isDm: any(named: 'isDm'),
        inviteUserIds: any(named: 'inviteUserIds'),
        encrypt: any(named: 'encrypt'),
      ),
    ).thenAnswer((_) async => '!new:example.org');
    final backend = BareChatBackend();
    expect(backend.rooms, isEmpty);

    await backend.createRoom(name: 'Fresh');

    expect(backend.rooms.map((r) => r.id), ['!new:example.org']);
    expect(backend.rooms.single.name, 'Fresh');
  });

  test('a created space is listed at once, as a space', () async {
    when(
      () => mock.createSpace(
        name: any(named: 'name'),
        topic: any(named: 'topic'),
        inviteUserIds: any(named: 'inviteUserIds'),
      ),
    ).thenAnswer((_) async => '!space:example.org');

    await BareChatBackend().createSpace(name: 'Team');

    expect(BareChatBackend().rooms.single.isSpace, isTrue);
  });

  test('a creation the server refuses leaves no row', () async {
    when(
      () => mock.createRoom(
        name: any(named: 'name'),
        topic: any(named: 'topic'),
        isDm: any(named: 'isDm'),
        inviteUserIds: any(named: 'inviteUserIds'),
        encrypt: any(named: 'encrypt'),
      ),
    ).thenThrow(Exception('forbidden'));

    await expectLater(
      BareChatBackend().createRoom(name: 'Refused'),
      throwsException,
    );

    expect(BareChatBackend().rooms, isEmpty);
  });

  test('a sync batch that beats the create reply stays the only row', () {
    final sync = SyncUseCase(mock, onNotificationResponse: null);
    sync.store.merge([BCRoom('!new:example.org', name: 'From server')]);

    sync.noteCreatedRoom(BCRoom('!new:example.org', name: 'Fresh'));

    expect(sync.store.rooms, hasLength(1));
    expect(sync.store.rooms.single.name, 'From server');
  });

  test('the sync batch replaces the created entry, not doubles it', () {
    final store = RoomStore()
      ..addMissing([BCRoom('!new:example.org', name: 'Fresh')]);

    store.merge([BCRoom('!new:example.org', name: 'From server')]);

    expect(store.rooms, hasLength(1));
    expect(store.rooms.single.name, 'From server');
  });
}
