// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/room_json_keys.dart';

enum BCMembership { join, invite, leave, knock, ban, unknown }

/// Parse a Matrix membership string into [BCMembership].
BCMembership parseMembership(String? m) {
  switch (m) {
    case 'join':
      return BCMembership.join;
    case 'invite':
      return BCMembership.invite;
    case 'leave':
      return BCMembership.leave;
    case 'knock':
      return BCMembership.knock;
    case 'ban':
      return BCMembership.ban;
    default:
      return BCMembership.unknown;
  }
}

/// REQ-CHAT-064/065: [queued] is a message durably persisted to matrix-sdk's
/// own send queue but not yet confirmed sent — still trying, or waiting to
/// retry after an offline/recoverable error. Deliberately distinct from
/// [error] (which means the send was actually given up on, e.g. a
/// non-recoverable failure like being kicked from the room): before this
/// fix, BOTH cases only ever showed as "Not sent" and had no persisted
/// counterpart at all, so reopening the room or restarting the app silently
/// dropped either kind of pending message with no way to tell "will retry"
/// apart from "gave up" even while it was still visible.
enum BCEventStatus { sending, sent, error, queued }

/// local-history: how far an own, server-accepted message has travelled.
enum BCDeliveryState { sent, delivered, read }

enum BCPushRuleState { notify, mentionsOnly, mute, unknown }

/// purpose: One server-side search hit (message body matched in a room).
class BCSearchResult {
  final String roomId;
  final String eventId;
  final String sender;
  final String body;
  final int ts;
  const BCSearchResult({
    required this.roomId,
    required this.eventId,
    required this.sender,
    required this.body,
    required this.ts,
  });

  factory BCSearchResult.fromJson(Map<String, dynamic> json) => BCSearchResult(
    roomId: json['room_id']?.toString() ?? '',
    eventId: json['event_id']?.toString() ?? '',
    sender: json['sender']?.toString() ?? '',
    body: json['body']?.toString() ?? '',
    ts: (json['ts'] as num?)?.toInt() ?? 0,
  );
}

/// purpose: One entry of a space's `m.space.child` hierarchy — richer than
/// [BCRoom.spaceChildren] (which is just the room-id list): carries the
/// `via`/`suggested`/`order` fields the Matrix spec defines for space
/// children, read via `barechat_get_space_children`.
class BCSpaceChild {
  final String roomId;
  final List<String> via;
  final bool suggested;
  final String? order;
  const BCSpaceChild({
    required this.roomId,
    this.via = const [],
    this.suggested = false,
    this.order,
  });

  factory BCSpaceChild.fromJson(Map<String, dynamic> json) => BCSpaceChild(
    roomId: json['room_id']?.toString() ?? '',
    via: (json['via'] as List?)?.map((e) => e.toString()).toList() ?? const [],
    suggested: json['suggested'] == true,
    order: json['order']?.toString(),
  );
}

/// A room of a space hierarchy as the server lists it
/// (`GET rooms/{roomId}/hierarchy`), joined or not.
class BCHierarchyRoom {
  final String roomId;
  final String? name;
  final String? topic;
  final String? avatarUrl;
  final String? roomType;
  final int numJoinedMembers;
  final String joinRule;
  final bool worldReadable;
  final bool guestCanJoin;
  final bool joined;
  final List<String> children;

  /// Server names from the parent's `m.space.child` event for this room;
  /// the hints a join of an unjoined child must carry.
  final List<String> via;
  const BCHierarchyRoom({
    required this.roomId,
    this.name,
    this.topic,
    this.avatarUrl,
    this.roomType,
    this.numJoinedMembers = 0,
    this.joinRule = 'public',
    this.worldReadable = false,
    this.guestCanJoin = false,
    this.joined = false,
    this.children = const [],
    this.via = const [],
  });

  factory BCHierarchyRoom.fromJson(
    Map<String, dynamic> json,
  ) => BCHierarchyRoom(
    roomId: json['room_id']?.toString() ?? '',
    name: json['name']?.toString(),
    topic: json['topic']?.toString(),
    avatarUrl: json['avatar_url']?.toString(),
    roomType: json['room_type']?.toString(),
    numJoinedMembers: (json['num_joined_members'] as num?)?.toInt() ?? 0,
    joinRule: json['join_rule']?.toString() ?? 'public',
    worldReadable: json['world_readable'] == true,
    guestCanJoin: json['guest_can_join'] == true,
    joined: json['joined'] == true,
    children:
        (json['children'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    via: (json['via'] as List?)?.map((e) => e.toString()).toList() ?? const [],
  );
}

/// One page of a space hierarchy.
class BCHierarchyPage {
  final List<BCHierarchyRoom> rooms;
  final String? nextBatch;
  const BCHierarchyPage({this.rooms = const [], this.nextBatch});

  factory BCHierarchyPage.fromJson(Map<String, dynamic> json) =>
      BCHierarchyPage(
        rooms:
            (json['rooms'] as List?)
                ?.map(
                  (r) => BCHierarchyRoom.fromJson(r as Map<String, dynamic>),
                )
                .toList() ??
            const [],
        nextBatch: json['next_batch']?.toString(),
      );
}

/// One page of thread replies: events in the core's event JSON shape.
class BCThreadPage {
  final List<Map<String, dynamic>> events;
  final String? nextBatch;
  final String? prevBatch;
  const BCThreadPage({this.events = const [], this.nextBatch, this.prevBatch});

  factory BCThreadPage.fromJson(Map<String, dynamic> json) => BCThreadPage(
    events:
        (json['events'] as List?)
            ?.map((e) => Map<String, dynamic>.from(e as Map))
            .toList() ??
        const [],
    nextBatch: json['next_batch']?.toString(),
    prevBatch: json['prev_batch']?.toString(),
  );
}

/// A read receipt with the thread it applies to (`threadId` is `main`, a
/// thread root event id, or null for an unthreaded receipt).
class BCThreadReceipt {
  final String userId;
  final int ts;
  final String? threadId;
  const BCThreadReceipt({required this.userId, this.ts = 0, this.threadId});

  factory BCThreadReceipt.fromJson(Map<String, dynamic> json) =>
      BCThreadReceipt(
        userId: json['user_id']?.toString() ?? '',
        ts: (json['ts'] as num?)?.toInt() ?? 0,
        threadId: json['thread_id']?.toString(),
      );
}

/// purpose: Device info for E2EE verification.
class BCDevice {
  final String deviceId;
  final String? displayName;
  final bool isVerified;
  /// The device this session runs as.
  final bool isCurrent;
  BCDevice({
    required this.deviceId,
    this.displayName,
    this.isVerified = false,
    this.isCurrent = false,
  });

  factory BCDevice.fromJson(Map<String, dynamic> json) => BCDevice(
    deviceId: json['device_id']?.toString() ?? '',
    displayName: json['display_name']?.toString(),
    isVerified: json['is_verified'] == true,
    isCurrent: json['is_current'] == true,
  );
}

/// START_BCUSER
/// purpose: User model for Matrix member data.
/// Fields map to JSON from barechat_get_members Rust FFI.
/// powerLevel: 0 = default, 50 = moderator, 100 = admin (Matrix convention).
/// END_BCUSER
class BCUser {
  final String userId;
  final String? displayName;
  final String? avatarUrl;
  final String? membership;
  final int? powerLevel;

  /// Display name as the Matrix spec says to show it, computed by the core
  /// over the room's members (a name two members share, or one that looks like
  /// a user id, comes as `name (@id)`). Null when the member has no display
  /// name or the source is not a member list.
  final String? disambiguatedName;
  BCUser(
    this.userId, {
    this.displayName,
    this.avatarUrl,
    this.membership,
    this.powerLevel,
    this.disambiguatedName,
  });
}

/// What the own user may do in a room, as the core decided it from the room's
/// power levels (`own_permissions` in the room row).
class BCRoomPermissions {
  final bool canRedactOther;
  final bool canRedactOwn;
  final bool canManageSpaceChildren;
  const BCRoomPermissions({
    this.canRedactOther = false,
    this.canRedactOwn = false,
    this.canManageSpaceChildren = false,
  });

  /// Null when the row carries no permissions (power levels not known yet).
  static BCRoomPermissions? fromJson(Object? json) {
    if (json is! Map) return null;
    return BCRoomPermissions(
      canRedactOther: json['can_redact_other'] == true,
      canRedactOwn: json['can_redact_own'] == true,
      canManageSpaceChildren: json['can_manage_space_children'] == true,
    );
  }
}

class BCRoom {
  final String id;
  final String? name;
  final String? topic;
  final String? avatarUrl;
  final String? canonicalAlias;
  final bool isDirectChat;
  final bool isSpace;
  final bool isEncrypted;

  /// Whether the source of this room actually carried an encryption state.
  /// `false` means [isEncrypted] is only the default, not a reading: the
  /// single-room lookup does not report the field at all, and a missing
  /// field must not be read as "this room is not encrypted".
  final bool encryptionReported;
  final List<String> spaceChildren;

  /// Matrix join rule: 'public' | 'invite' | 'private' | 'knock' |
  /// 'restricted' | 'knock_restricted' | null (unknown). REQ-ROOM-008: lets
  /// the UI show whether a room requires space membership to join.
  final String? joinRule;

  /// The own user's permissions here per the core; null while unknown.
  final BCRoomPermissions? ownPermissions;

  /// When [joinRule] is 'restricted'/'knock_restricted': the space room ids
  /// whose membership grants access to this room.
  final List<String> restrictedAllowRoomIds;
  final BCMembership membership;
  final int notificationCount;
  final int highlightCount;
  final int unreadCount;
  final bool hasNewMessages;

  /// True when the core already merged the unread state (the row carried
  /// merged_notification_count / merged_unread_count / merged_has_new_messages);
  /// then the three fields above hold the merged values and RoomStore.merge
  /// takes them verbatim. False for rows from fake backends / older cores.
  final bool unreadMerged;
  bool isFavourite = false;
  // REQ-ROOM-029: mutable (like isFavourite/isMuted above) so AppState can
  // apply an optimistic local update the instant the user marks/unmarks a
  // room low-priority, ahead of the next sync round-trip confirming it.
  bool isLowPriority;
  // REQ-ROOM-030/REQ-FIND-009: mutable for the same reason as isFavourite/
  // isLowPriority above — AppState.setArchived applies an optimistic local
  // update immediately, ahead of the next sync confirming the server-side
  // im.barechat.archived tag.
  bool isArchived;
  final bool isMarkedUnread;
  final Map<String, int> tags;
  final List<String> pinnedEventIds;
  final String? fullyRead;
  final BCEvent? latestEvent;
  final int latestEventTime;

  /// Time of the latest event that should lift the room in the chat list (see
  /// [RoomStore.bumpsOrder]): 0 when not known, then [sortTime] falls back to
  /// [latestEventTime]. Set only by [RoomStore].
  final int activityTime;

  /// Server timestamp of the user's own membership event in this room (its
  /// creation or join), 0 when unknown. Only the ordering fallback for a room
  /// with no cached last event; see [sortTime].
  final int joinedAtTime;

  /// The chat-list ordering key: the last event's time, else the time the
  /// user became a member (a room just created or joined has no message yet).
  int get sortTime => activityTime > 0
      ? activityTime
      : (latestEventTime > 0 ? latestEventTime : joinedAtTime);
  final int memberCount;

  /// Members still in the `invite` state (asked in, not yet answered); 0
  /// when the core reported none or has not reported the field.
  final int invitedMemberCount;
  final List<String> typingUserIds;
  bool isMuted = false;

  /// Every message-like timeline event this room's sync update carried in
  /// the poll that produced this [BCRoom] snapshot (REQ-CALL-002/003) — NOT
  /// persisted/merged like the other fields, since it's only meaningful for
  /// the single poll cycle that produced it. [latestEvent] only ever holds
  /// the single most-recent event, which would silently drop e.g. several
  /// `m.call.candidates` events fired in a burst between two polls; this
  /// carries all of them, in order. Empty for a room untouched by codegen
  /// consumers that don't care (only [SyncUseCase]'s call-signal watcher
  /// reads this today).
  final List<BCEvent> newEvents;

  /// How many messages in a row, ending with [latestEvent], one sender posted
  /// with the same body: the row shows such a run once, with this count.
  /// Kept by [RoomStore.merge] across sync ticks; 0 or 1 means no repeat.
  final int latestRepeat;

  /// True when the homeserver capped the timeline in this sync and handed over
  /// only its tail — Matrix signals this with `limited: true` on the room's
  /// timeline. Until this flag exists, a truncated sync is indistinguishable
  /// from a complete one, and the room renders the tail it was given as if it
  /// were the whole history.
  final bool limited;

  /// The pagination token that precedes what [limited] withheld: the server's
  /// `prev_batch`. It is the only pointer to the messages that were left out,
  /// so a client that drops it can never complete a capped room.
  final String? prevBatch;

  /// REQ-ROOM-042: [name] as reported by the backend, but only when it is
  /// actually trustworthy — `null` in every other case, including when the
  /// backend-supplied string is the literal "Empty Room" while this room's
  /// own [memberCount] says otherwise (a room BareChat's own local state
  /// already knows has several real members). REQ-ROOM-025 verified the
  /// "Empty Room" fallback is CORRECT for a genuinely solo room
  /// (memberCount <= 1); this only distrusts it once memberCount
  /// contradicts it. Callers that want a bespoke fallback for "no
  /// trustworthy name" (e.g. a dialog title) should use this directly, e.g.
  /// `room.trustedName ?? 'Room Invite'`; callers that just want the best
  /// available room label should use [displayName] instead.
  String? get trustedName {
    final n = name;
    if (n == null) return null;
    if (n == 'Empty Room' && memberCount > 1) return null;
    return n;
  }

  /// REQ-ROOM-042: the single, shared place that decides what name to show
  /// for this room — every UI surface that displays a room's name (chat
  /// list row, notification title/summary, space browser, forward/switch
  /// dialogs, etc.) must go through this getter rather than reading [name]
  /// directly, so there is exactly one decision instead of one per call
  /// site. Falls through to the Matrix room-name-calculation algorithm's
  /// own next steps whenever [trustedName] isn't usable: canonical alias,
  /// then the raw room id — never the self-contradictory "Empty Room"
  /// placeholder for a room that demonstrably is not empty.
  String get displayName => trustedName ?? canonicalAlias ?? id;

  BCRoom(
    this.id, {
    this.name,
    this.topic,
    this.avatarUrl,
    this.canonicalAlias,
    this.isDirectChat = false,
    this.isSpace = false,
    this.isEncrypted = false,
    this.encryptionReported = true,
    this.spaceChildren = const [],
    this.joinRule,
    this.ownPermissions,
    this.restrictedAllowRoomIds = const [],
    this.membership = BCMembership.join,
    this.notificationCount = 0,
    this.highlightCount = 0,
    this.unreadCount = 0,
    this.hasNewMessages = false,
    this.unreadMerged = false,
    this.isFavourite = false,
    this.isLowPriority = false,
    this.isArchived = false,
    this.isMarkedUnread = false,
    this.tags = const {},
    this.pinnedEventIds = const [],
    this.fullyRead,
    this.latestEvent,
    this.latestEventTime = 0,
    this.activityTime = 0,
    this.joinedAtTime = 0,
    this.memberCount = 0,
    this.invitedMemberCount = 0,
    this.typingUserIds = const [],
    this.newEvents = const [],
    this.latestRepeat = 0,
    this.limited = false,
    this.prevBatch,
  });

  factory BCRoom.fromJson(Map<String, dynamic> json) {
    return BCRoom(
      json[RoomJsonKeys.id]?.toString() ?? '',
      name: json[RoomJsonKeys.name]?.toString(),
      topic: json[RoomJsonKeys.topic]?.toString(),
      avatarUrl: json[RoomJsonKeys.avatarUrl]?.toString(),
      canonicalAlias: json[RoomJsonKeys.canonicalAlias]?.toString(),
      isDirectChat: json[RoomJsonKeys.isDirectChat] == true,
      isSpace: json[RoomJsonKeys.isSpace] == true,
      isEncrypted: json[RoomJsonKeys.isEncrypted] == true,
      encryptionReported: json[RoomJsonKeys.isEncrypted] is bool,
      spaceChildren:
          (json[RoomJsonKeys.spaceChildren] as List?)?.cast<String>() ?? [],
      joinRule: json[RoomJsonKeys.joinRule]?.toString(),
      ownPermissions: BCRoomPermissions.fromJson(
        json[RoomJsonKeys.ownPermissions],
      ),
      restrictedAllowRoomIds:
          (json[RoomJsonKeys.restrictedAllowRoomIds] as List?)
              ?.cast<String>() ??
          [],
      membership: parseMembership(json[RoomJsonKeys.membership]?.toString()),
      unreadMerged:
          json[RoomJsonKeys.mergedNotificationCount] != null ||
          json[RoomJsonKeys.mergedUnreadCount] != null ||
          json[RoomJsonKeys.mergedHasNewMessages] != null,
      notificationCount:
          ((json[RoomJsonKeys.mergedNotificationCount] ??
                      json[RoomJsonKeys.notificationCount])
                  as num?)
              ?.toInt() ??
          0,
      highlightCount: (json[RoomJsonKeys.highlightCount] as num?)?.toInt() ?? 0,
      unreadCount:
          ((json[RoomJsonKeys.mergedUnreadCount] ??
                      json[RoomJsonKeys.unreadCount])
                  as num?)
              ?.toInt() ??
          0,
      hasNewMessages:
          (json[RoomJsonKeys.mergedHasNewMessages] ??
              json[RoomJsonKeys.hasNewMessages]) ==
          true,
      isFavourite: json[RoomJsonKeys.isFavourite] == true,
      isLowPriority: json[RoomJsonKeys.isLowPriority] == true,
      isArchived: json[RoomJsonKeys.isArchived] == true,
      isMarkedUnread: json[RoomJsonKeys.isMarkedUnread] == true,
      tags:
          (json[RoomJsonKeys.tags] as Map<String, dynamic>?)?.map(
            (k, v) => MapEntry(k, (v as num).toInt()),
          ) ??
          {},
      pinnedEventIds:
          (json[RoomJsonKeys.pinnedEventIds] as List?)?.cast<String>() ?? [],
      fullyRead: json[RoomJsonKeys.fullyRead]?.toString(),
      latestEvent:
          json[RoomJsonKeys.latestEvent] != null &&
              json[RoomJsonKeys.latestEvent] is Map
          ? BCEvent.fromJson(
              json[RoomJsonKeys.latestEvent] as Map<String, dynamic>,
            )
          : null,
      latestEventTime:
          (json[RoomJsonKeys.latestEventTime] as num?)?.toInt() ?? 0,
      joinedAtTime: (json[RoomJsonKeys.joinedAt] as num?)?.toInt() ?? 0,
      memberCount: (json[RoomJsonKeys.memberCount] as num?)?.toInt() ?? 0,
      invitedMemberCount:
          (json[RoomJsonKeys.invitedMemberCount] as num?)?.toInt() ?? 0,
      typingUserIds:
          (json[RoomJsonKeys.typingUserIds] as List?)?.cast<String>() ??
          const [],
      newEvents:
          (json[RoomJsonKeys.newEvents] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(BCEvent.fromJson)
              .toList() ??
          const [],
      limited: json[RoomJsonKeys.limited] == true,
      prevBatch: json[RoomJsonKeys.prevBatch]?.toString(),
    );
  }

  /// Copy with field overrides (used by RoomStore merge).
  ///
  /// [newEvents] defaults to an EMPTY list, not `this.newEvents`, unlike
  /// every other field here: it documents "this poll cycle's timeline
  /// delta" (see the field doc comment) and must not silently resurrect a
  /// previous cycle's events when a caller updates other fields without
  /// re-stating them. [RoomStore.merge] always passes the incoming batch
  /// entry's own [newEvents] explicitly for a room actually touched this
  /// tick (see its own comment for why a previous version of this method
  /// dropped the parameter entirely, silently discarding every live
  /// message/call-signal event for any room already known to the store).
  BCRoom copyWith({
    String? name,
    String? topic,
    String? avatarUrl,
    bool? isEncrypted,
    BCMembership? membership,
    int? notificationCount,
    int? highlightCount,
    int? unreadCount,
    bool? hasNewMessages,
    bool? isFavourite,
    bool? isLowPriority,
    bool? isArchived,
    BCEvent? latestEvent,
    int? latestEventTime,
    int? activityTime,
    int? joinedAtTime,
    int? memberCount,
    int? invitedMemberCount,
    List<String>? typingUserIds,
    List<String>? spaceChildren,
    String? joinRule,
    BCRoomPermissions? ownPermissions,
    List<String>? restrictedAllowRoomIds,
    List<BCEvent>? newEvents,
    int? latestRepeat,
    bool? limited,
    String? prevBatch,
  }) {
    return BCRoom(
      id,
      name: name ?? this.name,
      topic: topic ?? this.topic,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      canonicalAlias: canonicalAlias,
      isDirectChat: isDirectChat,
      isSpace: isSpace,
      isEncrypted: isEncrypted ?? this.isEncrypted,
      encryptionReported: isEncrypted != null || encryptionReported,
      spaceChildren: spaceChildren ?? this.spaceChildren,
      joinRule: joinRule ?? this.joinRule,
      ownPermissions: ownPermissions ?? this.ownPermissions,
      restrictedAllowRoomIds:
          restrictedAllowRoomIds ?? this.restrictedAllowRoomIds,
      membership: membership ?? this.membership,
      notificationCount: notificationCount ?? this.notificationCount,
      highlightCount: highlightCount ?? this.highlightCount,
      unreadCount: unreadCount ?? this.unreadCount,
      hasNewMessages: hasNewMessages ?? this.hasNewMessages,
      isFavourite: isFavourite ?? this.isFavourite,
      isLowPriority: isLowPriority ?? this.isLowPriority,
      isArchived: isArchived ?? this.isArchived,
      isMarkedUnread: isMarkedUnread,
      tags: tags,
      pinnedEventIds: pinnedEventIds,
      fullyRead: fullyRead,
      latestEvent: latestEvent ?? this.latestEvent,
      latestEventTime: latestEventTime ?? this.latestEventTime,
      activityTime: activityTime ?? this.activityTime,
      joinedAtTime: joinedAtTime ?? this.joinedAtTime,
      memberCount: memberCount ?? this.memberCount,
      invitedMemberCount: invitedMemberCount ?? this.invitedMemberCount,
      typingUserIds: typingUserIds ?? this.typingUserIds,
      newEvents: newEvents ?? const [],
      latestRepeat: latestRepeat ?? this.latestRepeat,
      limited: limited ?? false,
      prevBatch: prevBatch,
    )..isMuted = isMuted;
  }

  @override
  bool operator ==(Object other) => other is BCRoom && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// The kinds of service line; neighbours of one kind read the same.
enum BCServiceKind { encryption, membership, created, settings }

class BCEvent {
  String id;
  final String? senderId;
  final String? senderName;
  final String? body;
  final String? formattedBody;
  final String? messageType;
  final String? eventType;
  final int originServerTs;
  final bool redacted;
  BCEventStatus status;
  final Map<String, dynamic>? content;

  /// Why the core could not decrypt this event: `'waiting'` (the key may still
  /// arrive), `'unavailable'` (it will not arrive) or null/`'unknown'`
  /// (no information: show the generic text). Set by the Rust core as
  /// `utd_reason` only on undecryptable events.
  final String? utdReason;

  /// True when the core decrypted this event (`was_encrypted`): proof that its
  /// room is encrypted, whatever the room's own flag says. False on plain,
  /// undecryptable and locally made events.
  final bool wasEncrypted;

  /// True when the core says this message came from the server in clear
  /// (`was_encrypted: false`). False for a decrypted one and for everything
  /// with no such word: an own send under way, a state or undecryptable event.
  final bool arrivedPlain;

  /// The `state_key` of a state event; null for anything that is not one.
  final String? stateKey;

  /// A state event that took the place of an earlier one of its type and key.
  final bool replacesState;

  /// True for the event that turned encryption on: the room state event, and
  /// not a later one repeating it.
  bool get startsEncryption =>
      eventType == 'm.room.encryption' && stateKey == '' && !replacesState;

  /// What the service line of this state event says.
  BCServiceKind get serviceKind => switch (eventType) {
    'm.room.encryption' when stateKey == '' => BCServiceKind.encryption,
    'm.room.member' || 'm.room.third_party_invite' => BCServiceKind.membership,
    'm.room.create' => BCServiceKind.created,
    _ => BCServiceKind.settings,
  };

  /// True for a state event the timeline shows as a short service line. A
  /// live location is a state event with a bubble of its own.
  bool get isServiceEvent =>
      stateKey != null &&
      eventType != 'm.beacon_info' &&
      eventType != 'org.matrix.msc3672.beacon_info';

  /// The transaction id the sending device gave this event, as the core
  /// reports it (`transaction_id`) on the own account's events. It names the
  /// local echo (`queued-<txn>`) of the same send; null when not reported.
  final String? transactionId;

  /// True when the core's push rules marked this event as a highlight (an
  /// @mention of the own user or a keyword rule). Set as `highlight` on events
  /// of a sync delta; false when the core did not report it.
  final bool highlight;

  /// True when the core says this wedged own send (a `queued-<txn>` bubble of
  /// a pending-sends entry with `can_retry`) can be sent again through
  /// `retryPendingSend`. The core decides; nothing derives it from the
  /// message type or the wedge reason. False for every other event.
  final bool canRetry;

  BCEvent(
    this.id, {
    this.senderId,
    this.senderName,
    this.body,
    this.formattedBody,
    this.messageType,
    this.eventType,
    this.originServerTs = 0,
    this.redacted = false,
    this.status = BCEventStatus.sent,
    this.content,
    this.utdReason,
    this.wasEncrypted = false,
    this.arrivedPlain = false,
    this.stateKey,
    this.replacesState = false,
    this.highlight = false,
    this.transactionId,
    this.canRetry = false,
  });

  /// True for an event that is never a visible message in a preview: a
  /// reaction or a redaction (of a reaction or anything else).
  bool get isInvisibleForPreview => isReaction || isRedaction;

  /// Room state events that carry no text a chat-list row could show (a member
  /// joined or left, a rename, a power-level change). Such an event as a
  /// room's newest event says nothing about its last message: the row would
  /// read empty, and the preview fetch would stop at it instead of reaching
  /// the (possibly undecryptable) messages behind it.
  bool get isStateNoiseForPreview => switch (eventType) {
    'm.room.member' ||
    'm.room.name' ||
    'm.room.topic' ||
    'm.room.avatar' ||
    'm.room.power_levels' ||
    'm.room.join_rules' ||
    'm.room.history_visibility' ||
    'm.room.guest_access' ||
    'm.room.canonical_alias' ||
    'm.room.create' ||
    'm.room.encryption' ||
    'm.room.pinned_events' ||
    'm.room.server_acl' ||
    'm.space.child' ||
    'm.space.parent' => true,
    _ => false,
  };

  /// True when this event cannot stand as a chat-list preview: invisible
  /// ([isInvisibleForPreview]) or a bare state event ([isStateNoiseForPreview]).
  /// An undecryptable event is NOT such an event: it is a valid preview.
  bool get isUnpreviewable => isInvisibleForPreview || isStateNoiseForPreview;

  /// Copy carrying the sender's room-member display name.
  BCEvent withSenderName(String? name) => BCEvent(
    id,
    senderId: senderId,
    senderName: name,
    body: body,
    formattedBody: formattedBody,
    messageType: messageType,
    eventType: eventType,
    originServerTs: originServerTs,
    redacted: redacted,
    status: status,
    content: content,
    utdReason: utdReason,
    wasEncrypted: wasEncrypted,
    arrivedPlain: arrivedPlain,
    stateKey: stateKey,
    replacesState: replacesState,
    highlight: highlight,
    transactionId: transactionId,
    canRetry: canRetry,
  );

  /// Image caption extracted from content (#2438, #2305)
  String? get caption {
    if (content == null) return null;
    final file = content!['file'];
    final info = content!['info'];
    final c = file is Map ? file['caption']?.toString() : null;
    final ci = info is Map ? info['caption']?.toString() : null;
    return c ?? ci;
  }

  DateTime? get timestamp => originServerTs > 0
      ? DateTime.fromMillisecondsSinceEpoch(originServerTs)
      : null;

  String? get fileName => body?.isNotEmpty == true ? body : null;

  /// Reply-target event ID (`m.in_reply_to`) — used for the reply-quote
  /// preview in message_bubble.dart. NOT a real Matrix thread relation
  /// despite the name (kept as-is: renaming would touch every call site
  /// that treats "has a quoted-reply preview" as the condition) — see
  /// [threadRelationRootId] for the actual `m.thread` relation
  /// (REQ-CHAT-058, #2874).
  String? get threadRoot =>
      content?['m.relates_to']?['m.in_reply_to']?['event_id']?.toString();

  /// REQ-CHAT-058: this event's real Matrix thread root, via the spec's
  /// `m.relates_to: {rel_type: "m.thread", event_id: ...}` relation
  /// (MSC3440/"Threading", stable in the spec) — null when this event
  /// isn't part of any thread.
  String? get threadRelationRootId {
    final relatesTo = content?['m.relates_to'];
    if (relatesTo is! Map) return null;
    if (relatesTo['rel_type'] != 'm.thread') return null;
    return relatesTo['event_id']?.toString();
  }

  /// Content key under which [BCEvent.fromJson] keeps the thread summary the
  /// server bundled with a thread root (`thread_summary` in the core's event
  /// JSON). Kept inside `content`, like the other `x_` markers, so every
  /// BCEvent copy carries it.
  static const threadSummaryContentKey = 'x_thread_summary';

  /// The bundled thread summary of a thread root, or null for an event that
  /// carries none. `count` is the number of replies the server counts, which
  /// includes replies not loaded into the timeline.
  Map<String, dynamic>? get _threadSummary {
    final t = content?[threadSummaryContentKey];
    return t is Map ? Map<String, dynamic>.from(t) : null;
  }

  /// Number of thread replies the server reports for this root, or null when
  /// the event carries no bundled summary.
  int? get threadSummaryCount {
    final c = _threadSummary?['count'];
    return c is num ? c.toInt() : null;
  }

  /// The newest reply of this root's thread as the server bundled it (already
  /// decrypted by the core), or null when none was bundled.
  BCEvent? get threadSummaryLatest {
    final l = _threadSummary?['latest_event'];
    if (l is! Map) return null;
    return BCEvent.fromJson(Map<String, dynamic>.from(l));
  }

  /// True when the server says the own user already took part in the thread.
  bool get threadSummaryParticipated =>
      _threadSummary?['current_user_participated'] == true;

  /// True if the message is a redaction of another event (#2004)
  bool get isRedaction => eventType == 'm.room.redaction';

  /// Id of the event this redaction removes, or null.
  String? get redactsId {
    final r = content?['redacts'];
    return r is String && r.isNotEmpty ? r : null;
  }

  /// START_BCEVENT_IS_REACTION
  /// purpose: True when this event is a reaction (annotation), whether
  ///   plaintext, decrypted (`m.reaction`), or still an encrypted event whose
  ///   cleartext relation is `m.annotation`.
  /// intent: A reaction is never a timeline bubble, never a counted message
  ///   and never an edit target; an encrypted room delivers it as
  ///   `m.room.encrypted`, so the type alone is not enough.
  /// END_BCEVENT_IS_REACTION
  bool get isReaction {
    if (eventType == 'm.reaction') return true;
    if (eventType != 'm.room.encrypted') return false;
    final relatesTo = content?['m.relates_to'];
    return relatesTo is Map && relatesTo['rel_type'] == 'm.annotation';
  }

  /// local-history: true when the other side redacted this message but this
  /// device kept the text (setting `allowErase` off). The marker lives in
  /// `content` so every BCEvent copy keeps it.
  bool get isRemoteDeleted => content?['x_remote_deleted'] == true;

  /// local-history: every kept version of an edited message, oldest first, as
  /// `{id, body, ts}` maps. Empty when the message was never edited or the
  /// `allowErase` setting kept no history.
  List<Map<String, dynamic>> get editHistory {
    final h = content?['x_edit_history'];
    if (h is! List) return const [];
    return [
      for (final v in h)
        if (v is Map) Map<String, dynamic>.from(v),
    ];
  }

  /// START_BCEVENT_IS_EDITED
  /// purpose: True when this event carries an edit — either it IS the
  ///   `m.replace` event (`m.relates_to.rel_type == "m.replace"`), or it is
  ///   the original that an applied edit left carrying `m.new_content`.
  /// intent: The timeline no longer holds replacement events at all
  ///   (`applyEdits` folds each one into its target), so "edited" has to be
  ///   readable from the original's own content, not only from a separate
  ///   event's relation. The relation branch stays for edit events seen
  ///   before they are folded in (search fixtures, notifications).
  /// END_BCEVENT_IS_EDITED
  bool get isEdited {
    if (content?['m.new_content'] is Map) return true;
    final relatesTo = content?['m.relates_to'];
    return relatesTo is Map && relatesTo['rel_type'] == 'm.replace';
  }

  /// REQ-E2EE-010: "self-destruct" / disappearing-message convention.
  ///
  /// Matrix (and MSC2312, which never landed as a real server-enforced
  /// mechanism) has no server-side TTL for messages — there is nothing a
  /// homeserver does on its own to expire an event. What's implemented here
  /// is a pragmatic, client-side-only convention, the same shape other
  /// Matrix clients that advertise "disappearing messages" use in practice:
  /// the sender stamps the message content with this custom field carrying
  /// an absolute expiry timestamp; every BareChat client that loads the
  /// event hides it locally once that time passes (see
  /// ChatController._sweepSelfDestructed); and if the *sender's own* client
  /// is still connected when the timer fires, it additionally issues a real
  /// `m.room.redaction` (ChatController._sweepSelfDestructed again, via
  /// BareChatBackend.redact) so the event is actually removed from the room
  /// for everyone, not just hidden in this client's UI. A recipient on a
  /// client that doesn't understand this field, or one that's offline when
  /// the timer fires and the sender is also offline, will still see the
  /// plaintext message — there is no way to prevent that without
  /// server-side enforcement, which the Matrix spec does not provide.
  /// Encryption is unaffected either way: this field rides inside the same
  /// (already end-to-end-encrypted, in an encrypted room) message content
  /// as `body`/`msgtype`, so it's exactly as protected as the message text.
  static const selfDestructContentKey = 'io.barechat.self_destruct';

  /// The absolute time this message should disappear, or null if it has no
  /// self-destruct timer.
  DateTime? get selfDestructAt {
    final sd = content?[selfDestructContentKey];
    if (sd is! Map) return null;
    final ts = sd['expires_at'];
    if (ts is! num) return null;
    return DateTime.fromMillisecondsSinceEpoch(ts.toInt());
  }

  /// Pure predicate: has this message's self-destruct timer elapsed as of
  /// [now]? [now] is a parameter (rather than reading `DateTime.now()`
  /// internally) purely so this is unit-testable without a real clock.
  /// Always false for a message with no timer.
  bool isSelfDestructExpiredAt(DateTime now) {
    final at = selfDestructAt;
    return at != null && !now.isBefore(at);
  }

  factory BCEvent.fromJson(Map<String, dynamic> json) {
    BCEventStatus parseStatus(String? s) {
      switch (s) {
        case 'sending':
          return BCEventStatus.sending;
        case 'sent':
          return BCEventStatus.sent;
        case 'error':
          return BCEventStatus.error;
        case 'queued':
          return BCEventStatus.queued;
        default:
          return BCEventStatus.sent;
      }
    }

    return BCEvent(
      json['id']?.toString() ?? '',
      senderId: json['sender_id']?.toString(),
      senderName: json['sender_name']?.toString(),
      body: json['body']?.toString(),
      formattedBody: json['formatted_body']?.toString(),
      messageType: () {
        final mt = json['message_type']?.toString();
        if ((mt == null || mt.isEmpty) &&
            json['event_type']?.toString() == 'm.sticker') {
          return 'm.sticker';
        }
        return mt;
      }(),
      eventType: json['event_type']?.toString(),
      originServerTs: (json['origin_server_ts'] as num?)?.toInt() ?? 0,
      redacted: json['redacted'] == true,
      status: parseStatus(json['status']?.toString()),
      utdReason: json['utd_reason'] is String
          ? json['utd_reason'] as String
          : null,
      wasEncrypted: json['was_encrypted'] == true,
      arrivedPlain: json['was_encrypted'] == false,
      stateKey: json['state_key'] is String
          ? json['state_key'] as String
          : null,
      replacesState: json['replaces_state'] == true,
      highlight: json['highlight'] == true,
      transactionId: json['transaction_id'] is String
          ? json['transaction_id'] as String
          : null,
      content: () {
        final c = json['content'] is Map
            ? json['content'] as Map<String, dynamic>
            : null;
        final top = json['redacts'];
        final summary = json['thread_summary'];
        if (summary is Map) {
          return <String, dynamic>{
            ...?c,
            if (top is String && (c == null || c['redacts'] == null))
              'redacts': top,
            threadSummaryContentKey: Map<String, dynamic>.from(summary),
          };
        }
        if (top is String && (c == null || c['redacts'] == null)) {
          return <String, dynamic>{...?c, 'redacts': top};
        }
        return c;
      }(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BCEvent && other.id == id && other.senderId == senderId;

  @override
  int get hashCode => id.hashCode ^ (senderId?.hashCode ?? 0);
}

class BCSyncResult {
  final String nextBatch;
  final List<BCRoom> rooms;
  BCSyncResult(this.nextBatch, {this.rooms = const []});
}

/// purpose: One Matrix VoIP call-signaling event surfaced from a sync poll
/// (REQ-CALL-002/003, REQ-E2EE-006) — `m.call.invite` / `m.call.answer` /
/// `m.call.candidates` / `m.call.hangup` / `m.call.reject`. Built from a
/// room's [BCRoom.newEvents] entry whose [BCEvent.eventType] starts with
/// `m.call.`; [type] is that suffix (e.g. `'invite'`).
class BCCallSignal {
  final String roomId;
  final String callId;
  final String type;
  final String senderId;
  final int originServerTs;
  final Map<String, dynamic> content;
  const BCCallSignal({
    required this.roomId,
    required this.callId,
    required this.type,
    required this.senderId,
    required this.originServerTs,
    required this.content,
  });
}

class BCMessagesResult {
  final List<BCEvent> events;
  final String end;
  final String start;

  /// REQ-MISC-026: true when these events came from the local
  /// `RoomEventCache` fallback (native's `barechat_get_messages`) because
  /// the live `/messages` call failed — e.g. offline. False for an ordinary
  /// live/successful fetch. Lets the UI tell a genuinely fresh timeline
  /// apart from one it could only recover from local history.
  final bool fromCache;
  BCMessagesResult(
    this.events, {
    this.end = '',
    this.start = '',
    this.fromCache = false,
  });
}
