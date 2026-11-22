// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The real shape of a freshly joined room: the sync entry that delivered it
// carried a stale member count (the joiner alone) and no encryption flag, and
// the room is not mentioned again. The open chat must still reach the
// server's truth (plain room: banner state, 2 members) without a reopen.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('stale join entry: plain banner state and 2 members arrive', () async {
    SharedPreferences.setMockInitialValues({});
    final mock = MockMatrixBackend();
    mock.fakeLogin('bob', 'https://example.org');
    when(() => mock.getRoom(any())).thenAnswer(
      (_) async => BCRoom.fromJson({'id': '!inv:x', 'name': 'Plain'}),
    );
    // The core asked the server: no m.room.encryption event.
    when(() => mock.getStateEvent(any(), any()))
        .thenAnswer((_) async => '{"unencrypted":true}');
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
      BCRoom.fromJson({'id': '!inv:x', 'membership': 'join', 'member_count': 1}),
    ]);

    final ctrl = ChatController('!inv:x', b);
    addTearDown(ctrl.dispose);
    await ctrl.loadRoomInfo();
    await Future<void>.delayed(Duration.zero);

    expect(ctrl.isConfirmedUnencrypted, isTrue);
    expect(ctrl.memberCount, 2);
  });
}
