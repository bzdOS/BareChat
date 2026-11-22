// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A room opened right after accepting an invite must show the room's real
// encryption state and member count, taken from the sync that delivered the
// join, even when that sync arrived before the chat controller existed.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('joined plain room: encryption known (plain) and 2 members', () async {
    SharedPreferences.setMockInitialValues({});
    final mock = MockMatrixBackend();
    mock.fakeLogin('bob', 'https://example.org');
    when(() => mock.joinRoom(any())).thenAnswer((_) async {});
    // The single-room lookup reports neither encryption nor members, and the
    // local state cache is still empty right after the join.
    when(() => mock.getRoom(any())).thenAnswer(
      (_) async => BCRoom.fromJson({'id': '!inv:x', 'name': 'Plain'}),
    );
    when(() => mock.getStateEvent(any(), any())).thenAnswer((_) async => null);
    BareChatBackend.injectTestBackend(mock);
    addTearDown(BareChatBackend.resetBackend);
    final b = BareChatBackend();
    b.syncStoreForTest.merge([
      BCRoom.fromJson({'id': '!inv:x', 'membership': 'invite'}),
    ]);
    await b.joinRoom('!inv:x');
    // The sync that delivers the joined room with its state.
    b.syncStoreForTest.merge([
      BCRoom.fromJson({
        'id': '!inv:x',
        'membership': 'join',
        'is_encrypted': false,
        'member_count': 2,
      }),
    ]);

    final ctrl = ChatController('!inv:x', b);
    addTearDown(ctrl.dispose);
    await ctrl.loadRoomInfo();

    expect(ctrl.encryptionKnown, isTrue);
    expect(ctrl.isEncrypted, isFalse);
    expect(ctrl.isConfirmedUnencrypted, isTrue);
    expect(ctrl.memberCount, 2);
  });
}
