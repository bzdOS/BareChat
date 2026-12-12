// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A freshly joined encrypted room whose encryption-state probe failed or came
// back stale must not be shown as unprotected once a decrypted message arrives:
// a decrypted event is proof of encryption (the core reports it as
// `was_encrypted`), for the room banner and for the message's own marker.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

BCEvent _decrypted() => BCEvent.fromJson({
  'id': r'$first:x',
  'sender_id': '@a:x',
  'event_type': 'm.room.message',
  'message_type': 'm.text',
  'body': 'first',
  'origin_server_ts': 1700000000000,
  'was_encrypted': true,
});

BCEvent _plain() => BCEvent.fromJson({
  'id': r'$plain:x',
  'sender_id': '@a:x',
  'event_type': 'm.room.message',
  'message_type': 'm.text',
  'body': 'plain',
  'origin_server_ts': 1700000000001,
});

Future<ChatController> _open(
  MockMatrixBackend mock,
  Future<String?> Function() probe,
) async {
  SharedPreferences.setMockInitialValues({});
  mock.fakeLogin('bob', 'https://example.org');
  when(() => mock.getRoom(any())).thenAnswer(
    (_) async => BCRoom.fromJson({'id': '!n:x', 'name': 'New'}),
  );
  when(() => mock.getStateEvent(any(), any())).thenAnswer((_) => probe());
  when(() => mock.getMembers(any())).thenAnswer(
    (_) async => [
      BCUser('@a:x', membership: 'join'),
      BCUser('@b:x', membership: 'join'),
    ],
  );
  BareChatBackend.injectTestBackend(mock);
  addTearDown(BareChatBackend.resetBackend);
  final b = BareChatBackend();
  b.syncStoreForTest.merge([
    BCRoom.fromJson({'id': '!n:x', 'membership': 'join', 'member_count': 1}),
  ]);
  final ctrl = ChatController('!n:x', b);
  addTearDown(ctrl.dispose);
  await ctrl.loadRoomInfo();
  await Future<void>.delayed(Duration.zero);
  return ctrl;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('probe failed: unknown, then a decrypted event makes it encrypted',
      () async {
    final ctrl = await _open(MockMatrixBackend(), () async {
      throw Exception('network down');
    });
    expect(ctrl.encryptionKnown, isFalse, reason: 'the probe failed');
    expect(ctrl.isConfirmedUnencrypted, isFalse);

    ctrl.events = [_decrypted()];

    expect(ctrl.isEncrypted, isTrue);
    expect(ctrl.isConfirmedUnencrypted, isFalse,
        reason: 'no "not protected" banner for a room that decrypts');
  });

  test('stale "plain" answer is overruled by a decrypted event', () async {
    final ctrl = await _open(
      MockMatrixBackend(),
      () async => '{"unencrypted":true}',
    );
    ctrl.events = [_decrypted()];
    expect(ctrl.isEncrypted, isTrue);
    expect(ctrl.isConfirmedUnencrypted, isFalse);
  });

  test('a decrypted event is marked encrypted by itself, a plain one is not',
      () async {
    final ctrl = await _open(MockMatrixBackend(), () async {
      throw Exception('network down');
    });
    expect(ctrl.isEncrypted, isFalse, reason: 'room flag is not set here');
    final d = _decrypted();
    final p = _plain();
    expect(ctrl.eventIsEncrypted(d), isTrue,
        reason: 'the marker follows the event, not only the room flag');
    expect(ctrl.eventIsEncrypted(p), isFalse);
  });
}
