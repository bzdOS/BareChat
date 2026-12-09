// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A picker that posts into a room (share target, forward, add to space) offers
// only joined rooms, in the core's chat-list order; a pending invite is never
// offered, however its position in the core order is.
import 'package:barechat/barechat/backend/room_core_order.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/share_intent_handler.dart';
import 'package:barechat/barechat/ui/share_target_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

List<BCRoom> _rooms() => [
  BCRoom('!inv_old:x', name: 'Old invite', latestEventTime: 100,
      membership: BCMembership.invite),
  BCRoom('!joined_a:x', name: 'Joined A', latestEventTime: 5000),
  BCRoom('!inv_new:x', name: 'New invite', latestEventTime: 9000,
      membership: BCMembership.invite),
  BCRoom('!joined_b:x', name: 'Joined B', latestEventTime: 7000),
  BCRoom('!left:x', name: 'Left', latestEventTime: 8000,
      membership: BCMembership.leave),
];

List<String> _ids(List<BCRoom> l) => [for (final r in l) r.id];

/// A live core whose chat list puts the invites first, as the core does.
class _InvitesFirst extends RustSdkBackend {
  @override
  Map<String, dynamic> chatListStateNow(String configJson) => {
    'ok': true,
    'rev': 1,
    'state': {
      'sections': {
        'invites': [
          {'id': '!inv_new:x'},
          {'id': '!inv_old:x'},
        ],
        'active': [
          {'id': '!joined_b:x'},
          {'id': '!joined_a:x'},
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

  test('no live core: no invite is returned, joined keep input order', () {
    final out = joinedRoomsInCoreOrder(_rooms(), ownUser: '@me:x');
    expect(
      _ids(out).where((i) => i.startsWith('!inv') || i == '!left:x'),
      isEmpty,
    );
    expect(_ids(out).toSet(), {'!joined_a:x', '!joined_b:x'});
  });

  test('live core with invites first: only joined rooms, in core order', () {
    final out = joinedRoomsInCoreOrder(
      _rooms(),
      ownUser: '@me:x',
      live: _InvitesFirst(),
    );
    expect(_ids(out), ['!joined_b:x', '!joined_a:x']);
  });

  test('orderRoomsByCore alone still lists invites first (not changed)', () {
    final out = orderRoomsByCore(
      _rooms(),
      ownUser: '@me:x',
      live: _InvitesFirst(),
    );
    expect(_ids(out).first, '!inv_new:x');
  });

  testWidgets('the share target page lists joined rooms only', (t) async {
    BareChatBackend().syncStoreForTest.merge(_rooms());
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
    expect(find.text('Joined A'), findsOneWidget);
    expect(find.text('Joined B'), findsOneWidget);
    expect(find.text('Old invite'), findsNothing);
    expect(find.text('New invite'), findsNothing);
    expect(find.text('Left'), findsNothing);
  });
}
