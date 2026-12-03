// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';

/// Counts the two member reads. `getMembers` stands for the network read
/// (`Room::members`, which syncs members first), `getMembersLocal` for
/// `members_no_sync`.
class _CountingBackend implements MatrixBackend, LocalMembersSource {
  int full = 0;
  int local = 0;

  @override
  Future<List<BCUser>> getMembers(String roomId) async {
    full++;
    return [BCUser('@bob:s.org', displayName: 'Bob', disambiguatedName: 'Bob')];
  }

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async {
    local++;
    return [BCUser('@bob:s.org', displayName: 'Bob', disambiguatedName: 'Bob')];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('chat-list preview sender names read members from the local store, '
      'never the network read', () async {
    final backend = _CountingBackend();
    final sync = SyncUseCase(backend);
    sync.store.merge([
      BCRoom(
        '!g:s.org',
        name: 'Group',
        latestEvent: BCEvent(
          '\$e1',
          senderId: '@bob:s.org',
          body: 'hi',
          eventType: 'm.room.message',
          originServerTs: 5,
        ),
        latestEventTime: 5,
      ),
    ]);

    await sync.debugResolveLatestSenderNames();

    expect(backend.local, 1, reason: 'one local read for the one room');
    expect(backend.full, 0, reason: 'a display-only read must not hit the net');
    expect(sync.store.byId('!g:s.org')!.latestEvent!.senderName, 'Bob');
  });
}
