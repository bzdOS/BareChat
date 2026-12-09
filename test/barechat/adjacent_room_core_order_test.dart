// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The room a swipe or Alt+arrow switches to is the neighbour in the core's
// chat-list order, whatever order the rooms were inserted into the store.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<BCRoom> _rooms() => [
  BCRoom('!quiet:x', name: 'Quiet New', latestEventTime: 9000),
  BCRoom(
    '!unread:x',
    name: 'Unread Old',
    latestEventTime: 2000,
    notificationCount: 3,
  ),
  BCRoom('!fav:x', name: 'Old Fav', latestEventTime: 1000, isFavourite: true),
  BCRoom('!left:x', name: 'Left', membership: BCMembership.leave),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  // Core order: fav, unread, quiet.
  test('neighbour comes from the core order, not insertion order', () {
    BareChatBackend().syncStoreForTest.merge(_rooms());
    final b = BareChatBackend();
    expect([for (final r in b.rooms) r.id].first, '!quiet:x');
    final ordered = b.roomsInCoreOrder;
    expect(
      adjacentJoinedRoom(ordered, '!fav:x', forward: true)?.id,
      '!unread:x',
    );
    expect(
      adjacentJoinedRoom(ordered, '!unread:x', forward: true)?.id,
      '!quiet:x',
    );
    expect(
      adjacentJoinedRoom(ordered, '!quiet:x', forward: true)?.id,
      '!fav:x',
    );
    expect(
      adjacentJoinedRoom(ordered, '!fav:x', forward: false)?.id,
      '!quiet:x',
    );
    expect(
      adjacentJoinedRoom(ordered, '!quiet:x', forward: false)?.id,
      '!unread:x',
    );
  });

  test('nothing to switch to', () {
    final one = [BCRoom('!a:x')];
    expect(adjacentJoinedRoom(one, '!a:x', forward: true), isNull);
    expect(adjacentJoinedRoom(_rooms(), '!left:x', forward: true), isNull);
    expect(adjacentJoinedRoom(_rooms(), '!nope:x', forward: true), isNull);
  });
}
