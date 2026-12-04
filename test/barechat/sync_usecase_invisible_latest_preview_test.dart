// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A room whose newest events are a redaction and a reaction
// (both invisible for the preview) must still show the newest visible message.
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  final List<BCSyncResult?> polls;
  final List<BCEvent> timeline;
  int _i = 0;
  int getMessagesCalls = 0;
  _Backend(this.polls, this.timeline);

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
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    getMessagesCalls++;
    return BCMessagesResult(timeline);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCRoom _room(BCEvent latest) => BCRoom(
  '!dacha:localhost',
  membership: BCMembership.join,
  latestEvent: latest,
  latestEventTime: latest.originServerTs,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final redaction = BCEvent('\$red',
      senderId: '@ilya:localhost',
      eventType: 'm.room.redaction',
      originServerTs: 3000);
  final reaction = BCEvent('\$rea',
      senderId: '@ilya:localhost',
      eventType: 'm.reaction',
      originServerTs: 2000);
  final message = BCEvent('\$msg',
      senderId: '@anna:localhost',
      eventType: 'm.room.message',
      messageType: 'm.text',
      body: 'hello from anna',
      originServerTs: 1000);

  testWidgets('latest redaction then reaction: preview is the visible message', (tester) async {
    final backend = _Backend(
      [BCSyncResult('b1', rooms: [_room(redaction)])],
      [redaction, reaction, message],
    );
    final useCase = SyncUseCase(backend);
    useCase.start();
    await tester.pump(const Duration(milliseconds: 1500));
    final r = useCase.store.byId('!dacha:localhost')!;
    expect(r.latestEvent?.id, '\$msg');
    expect(r.latestEvent?.body, 'hello from anna');
    useCase.stop();
    // stop() does not cancel a poll already in flight: it reschedules a 1 s
    // timer that then sees the loop stopped. Let that run out.
    await tester.pump(const Duration(milliseconds: 1100));
  });

  testWidgets('nothing visible in the last events: fetched once, not per batch', (tester) async {
    final backend = _Backend(
      [
        for (var i = 0; i < 4; i++) BCSyncResult('b$i', rooms: [_room(redaction)]),
      ],
      [redaction, reaction],
    );
    final useCase = SyncUseCase(backend);
    useCase.start();
    await tester.pump(const Duration(milliseconds: 4500));
    expect(backend.getMessagesCalls, 1);
    useCase.stop();
    // stop() does not cancel a poll already in flight: it reschedules a 1 s
    // timer that then sees the loop stopped. Let that run out.
    await tester.pump(const Duration(milliseconds: 1100));
  });
}
