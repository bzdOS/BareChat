// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Generic Matrix room-list rule: which joined rooms are "inactive" and belong
// in the collapsed section at the bottom of the chat list instead of
// competing with live chats. Pure Dart, derived from the room's own data on
// every list update, never stored: a new event moves [BCRoom.sortTime] inside
// the window and the room is active again by itself.
import 'package:barechat/barechat/domain/models.dart';

/// A room whose last activity is older than this is inactive.
const Duration kRoomInactiveAfter = Duration(days: 30);

/// True when [r] has had no activity for longer than [kRoomInactiveAfter].
///
/// Never inactive (the list must not hide what needs attention):
///  - an invite;
///  - a room with unread, notification, highlight, new-message or
///    marked-unread state, or one the caller knows is manually unread
///    ([manuallyUnread]);
///  - a favourite;
///  - a room whose activity time is unknown (`sortTime <= 0`): unknown is
///    not old.
bool isRoomInactive(
  BCRoom r, {
  required DateTime now,
  bool manuallyUnread = false,
}) {
  if (r.membership == BCMembership.invite ||
      r.isFavourite ||
      manuallyUnread ||
      r.isMarkedUnread ||
      r.hasNewMessages ||
      r.notificationCount > 0 ||
      r.highlightCount > 0) {
    return false;
  }
  final t = r.sortTime;
  if (t <= 0) return false;
  return t < now.subtract(kRoomInactiveAfter).millisecondsSinceEpoch;
}
