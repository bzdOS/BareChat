// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_activity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 8, 12);
  int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;
  const day = Duration(days: 1);

  BCRoom room({
    int latest = 0,
    int activity = 0,
    int notif = 0,
    int highlight = 0,
    bool markedUnread = false,
    bool fav = false,
    bool newMessages = false,
    BCMembership membership = BCMembership.join,
  }) => BCRoom(
    '!r:example.org',
    latestEventTime: latest,
    activityTime: activity,
    notificationCount: notif,
    highlightCount: highlight,
    isMarkedUnread: markedUnread,
    isFavourite: fav,
    hasNewMessages: newMessages,
    membership: membership,
  );

  test('threshold is 30 days', () {
    expect(kRoomInactiveAfter, const Duration(days: 30));
  });

  test('older than threshold is inactive, newer or equal is active', () {
    expect(isRoomInactive(room(latest: ago(day * 31)), now: now), isTrue);
    expect(
      isRoomInactive(
        room(latest: ago(day * 30 + const Duration(seconds: 1))),
        now: now,
      ),
      isTrue,
    );
    expect(isRoomInactive(room(latest: ago(day * 30)), now: now), isFalse);
    expect(isRoomInactive(room(latest: ago(day * 29)), now: now), isFalse);
  });

  test('activityTime wins over latestEventTime', () {
    expect(
      isRoomInactive(
        room(latest: ago(day * 90), activity: ago(day)),
        now: now,
      ),
      isFalse,
    );
  });

  test('unknown activity time is not old', () {
    expect(isRoomInactive(room(), now: now), isFalse);
  });

  test('unread, highlight, marked-unread, new messages keep a room active', () {
    final old = ago(day * 200);
    expect(isRoomInactive(room(latest: old, notif: 1), now: now), isFalse);
    expect(isRoomInactive(room(latest: old, highlight: 1), now: now), isFalse);
    expect(
      isRoomInactive(room(latest: old, markedUnread: true), now: now),
      isFalse,
    );
    expect(
      isRoomInactive(room(latest: old, newMessages: true), now: now),
      isFalse,
    );
    expect(
      isRoomInactive(room(latest: old), now: now, manuallyUnread: true),
      isFalse,
    );
    expect(isRoomInactive(room(latest: old), now: now), isTrue);
  });

  test('favourite and invite stay active', () {
    final old = ago(day * 200);
    expect(isRoomInactive(room(latest: old, fav: true), now: now), isFalse);
    expect(
      isRoomInactive(
        room(latest: old, membership: BCMembership.invite),
        now: now,
      ),
      isFalse,
    );
  });
}
