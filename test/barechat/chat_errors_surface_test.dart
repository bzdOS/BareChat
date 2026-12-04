// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-085: a failed poll vote and a failed room-upgrade join reach the
// caller. REQ-CHAT-086: link-preview entries of events that left the
// timeline are dropped.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!errs:localhost';

class _FakeBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> sendPollResponse(
    String roomId,
    String pollEventId,
    List<String> answerIds,
  ) async => throw StateError('vote refused');

  @override
  Future<void> joinRoom(String roomId, {List<String> via = const []}) async =>
      throw StateError('join refused');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _ev(String id, String body) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  ChatController make() {
    BareChatBackend.injectTestBackend(_FakeBackend());
    return ChatController(_roomId, BareChatBackend());
  }

  test('votePoll completes with the backend error', () async {
    final c = make();
    await expectLater(
      c.votePoll(_ev(r'$p', 'poll'), 'a1'),
      throwsA(isA<StateError>()),
    );
    c.dispose();
  });

  test('followRoomUpgrade throws when the join fails', () async {
    final c = make();
    c.tombstoneReplacementRoomId = '!new:localhost';
    Object? returned;
    Object? thrown;
    try {
      returned = await c.followRoomUpgrade();
    } catch (e) {
      thrown = e;
    }
    expect(thrown, isA<StateError>());
    expect(returned, isNull);
    c.dispose();
  });

  test('ogCache drops entries of events that left the timeline', () async {
    final c = make();
    c.events = [
      _ev(r'$e1', 'see https://a.example/x'),
      _ev(r'$e2', 'see https://b.example/y'),
    ];
    c.ogCache[r'$e1'] = [OGData(url: 'https://a.example/x', title: 'A')];
    c.ogCache[r'$e2'] = [OGData(url: 'https://b.example/y', title: 'B')];
    c.events = [_ev(r'$e2', 'see https://b.example/y')];
    c.prefetchOGs();
    expect(c.ogCache.keys, [r'$e2']);
    c.dispose();
  });
}
