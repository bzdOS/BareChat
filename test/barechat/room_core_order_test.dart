// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The order of a room list is the core's chat-list order, not one Dart decides:
//  - RoomStore.rooms holds no order of its own (insertion order);
//  - orderRoomsByCore / BareChatBackend.roomsInCoreOrder give the core's order
//    (favourites first, unread before read, then recency) and keep the rooms
//    the core's list does not show after the shown ones;
//  - the share target page lists rooms in that order.
import 'package:barechat/barechat/backend/room_core_order.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/chat_list_state.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/features/share_intent_handler.dart';
import 'package:barechat/barechat/ui/share_target_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<BCRoom> _fixture() => [
  BCRoom('!quiet:x', name: 'Quiet New', latestEventTime: 9000),
  BCRoom(
    '!unread:x',
    name: 'Unread Old',
    latestEventTime: 2000,
    notificationCount: 3,
  ),
  BCRoom('!fav:x', name: 'Old Fav', latestEventTime: 1000, isFavourite: true),
  BCRoom(
    '!space:x',
    name: 'Space',
    isSpace: true,
    latestEventTime: 500,
    spaceChildren: ['!child:x'],
  ),
  BCRoom('!child:x', name: 'Child Newest', latestEventTime: 99000),
];

const _coreOrder = ['!fav:x', '!unread:x', '!quiet:x', '!space:x', '!child:x'];

/// A live core whose model has not seen the newest room yet.
class _StaleLive extends RustSdkBackend {
  _StaleLive(this.known);
  final List<String> known;
  @override
  Map<String, dynamic> chatListStateNow(String configJson) => {
    'ok': true,
    'rev': 1,
    'state': {
      'sections': {
        'active': [
          for (final id in known) {'id': id},
        ],
      },
    },
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  test('RoomStore.rooms holds no sort of its own', () {
    final store = RoomStore();
    store.merge(_fixture());
    expect(
      [for (final r in store.rooms) r.id],
      ['!quiet:x', '!unread:x', '!fav:x', '!space:x', '!child:x'],
    );
  });

  test('roomsInStateOrder follows the state, then appends the unnamed', () {
    final state = ChatListState.fromJson({
      'state': {
        'sections': {
          'active': [
            {'id': '!b:x'},
            {'id': '!a:x'},
          ],
        },
      },
    });
    final out = roomsInStateOrder([
      BCRoom('!a:x'),
      BCRoom('!c:x'),
      BCRoom('!b:x'),
    ], state);
    expect([for (final r in out) r.id], ['!b:x', '!a:x', '!c:x']);
  });

  test('orderRoomsByCore returns the core order, not the sortTime order', () {
    final out = orderRoomsByCore(_fixture(), ownUser: '@me:x');
    expect([for (final r in out) r.id], _coreOrder);
  });

  test('the backend lists rooms in core order', () {
    BareChatBackend().syncStoreForTest.merge(_fixture());
    expect([
      for (final r in BareChatBackend().roomsInCoreOrder) r.id,
    ], _coreOrder);
  });

  testWidgets('the share target page lists rooms in core order', (t) async {
    BareChatBackend().syncStoreForTest.merge(_fixture());
    t.view.physicalSize = const Size(800, 3000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCShareTargetPage(
          files: [SharedMediaFile(path: 'hello', type: SharedMediaType.text)],
        ),
      ),
    );
    await t.pumpAndSettle();
    double top(String s) => t.getTopLeft(find.text(s)).dy;
    final names = [
      'Old Fav',
      'Unread Old',
      'Quiet New',
      'Space',
      'Child Newest',
    ];
    for (var i = 0; i + 1 < names.length; i++) {
      expect(top(names[i]), lessThan(top(names[i + 1])), reason: names[i]);
    }
  });

  test('a live state that misses the newest room does not push it last', () {
    final rooms = [
      BCRoom('!old1:x', name: 'Old 1', latestEventTime: 1000),
      BCRoom('!old2:x', name: 'Old 2', latestEventTime: 2000),
      BCRoom('!new:x', name: 'Fresh', latestEventTime: 90000),
    ];
    final out = orderRoomsByCore(
      rooms,
      ownUser: '@me:x',
      live: _StaleLive(['!old2:x', '!old1:x']),
    );
    expect([for (final r in out) r.id], ['!new:x', '!old2:x', '!old1:x']);
  });
}
