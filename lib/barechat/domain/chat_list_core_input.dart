// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: What the UI hands the Rust core's chat list model: the user's
///   current choices (filter, search, folder, order, settings) as the core's
///   ChatListConfig JSON, and a room as the row JSON the core reads. Pure
///   mapping; no decision is taken here.
/// input: the UI state values and [BCRoom]s.
/// output: JSON-encodable maps with the exact keys of `chat_list.rs`
///   (`ChatListConfig`, `RowInput`) and `room_json.rs`.
library;

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_json_keys.dart';

/// The core's `ChatListConfig` as a JSON-encodable map.
///
/// [filter] is a `BCChatFilter` name (`all`, `unread`, `invites`, ...), which
/// is the core's `Filter` wire name. [autoArchiveDays] is the "archive inactive
/// rooms after N days" setting (REQ-FIND-009); 0 is off. The INACTIVE section's
/// window stays the core's fixed default.
Map<String, dynamic> chatListConfigJson({
  required String filter,
  required String query,
  required String? folder,
  required bool hideEmptySpaces,
  required bool manualOrder,
  required List<String> customOrder,
  required Iterable<String> manuallyUnread,
  required Map<String, String> folders,
  required bool autoAcceptInvites,
  required bool hideRead,
  required bool hideLowPriority,
  required int autoArchiveDays,
  int? nowMs,
}) => {
  'auto_archive_days': autoArchiveDays > 0 ? autoArchiveDays : 0,
  'auto_accept_invites': autoAcceptInvites,
  'hide_read': hideRead,
  'hide_low_priority': hideLowPriority,
  'manual_order': customOrder,
  'manual_order_mode': manualOrder,
  'manually_unread': manuallyUnread.toList(),
  'folders': folders,
  'view': {
    'filter': filter,
    'query': query,
    'folder': folder,
    'hide_empty_spaces': hideEmptySpaces,
  },
  'now_ms': ?nowMs,
};

/// A [BCEvent] as the core's `latest_event` object.
Map<String, dynamic> chatListEventJson(BCEvent e) => {
  'id': e.id,
  'sender_id': e.senderId,
  'sender_name': e.senderName,
  'body': e.body,
  'formatted_body': e.formattedBody,
  'message_type': e.messageType,
  'event_type': e.eventType,
  'origin_server_ts': e.originServerTs,
  'redacted': e.redacted,
  'content': e.content,
  'utd_reason': e.utdReason,
};

/// The inverse of [BCRoom.fromJson] for the fields the chat list model reads.
/// A room whose unread state was merged by the core keeps its `merged_*`
/// keys, so the core treats the counts as authoritative again.
Map<String, dynamic> chatListRowJson(BCRoom r) => {
  RoomJsonKeys.id: r.id,
  RoomJsonKeys.name: r.name,
  RoomJsonKeys.canonicalAlias: r.canonicalAlias,
  RoomJsonKeys.topic: r.topic,
  RoomJsonKeys.membership: r.membership.name,
  RoomJsonKeys.isDirectChat: r.isDirectChat,
  RoomJsonKeys.isSpace: r.isSpace,
  RoomJsonKeys.spaceChildren: r.spaceChildren,
  RoomJsonKeys.isFavourite: r.isFavourite,
  RoomJsonKeys.isLowPriority: r.isLowPriority,
  RoomJsonKeys.isArchived: r.isArchived,
  'is_muted': r.isMuted,
  RoomJsonKeys.isMarkedUnread: r.isMarkedUnread,
  RoomJsonKeys.notificationCount: r.notificationCount,
  RoomJsonKeys.highlightCount: r.highlightCount,
  RoomJsonKeys.unreadCount: r.unreadCount,
  RoomJsonKeys.hasNewMessages: r.hasNewMessages,
  if (r.unreadMerged) ...{
    RoomJsonKeys.mergedNotificationCount: r.notificationCount,
    RoomJsonKeys.mergedUnreadCount: r.unreadCount,
    RoomJsonKeys.mergedHasNewMessages: r.hasNewMessages,
  },
  RoomJsonKeys.fullyRead: r.fullyRead,
  RoomJsonKeys.latestEvent: r.latestEvent == null
      ? null
      : chatListEventJson(r.latestEvent!),
  RoomJsonKeys.latestEventTime: r.latestEventTime,
  RoomJsonKeys.joinedAt: r.joinedAtTime,
  RoomJsonKeys.memberCount: r.memberCount,
  if (r.encryptionReported) RoomJsonKeys.isEncrypted: r.isEncrypted,
  RoomJsonKeys.typingUserIds: r.typingUserIds,
};
