// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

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

/// purpose: Device info for E2EE verification.
class BCDevice {
  final String deviceId;
  final String? displayName;
  final bool isVerified;
  BCDevice({required this.deviceId, this.displayName, this.isVerified = false});

  factory BCDevice.fromJson(Map<String, dynamic> json) => BCDevice(
    deviceId: json['device_id']?.toString() ?? '',
    displayName: json['display_name']?.toString(),
    isVerified: json['is_verified'] == true,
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
  BCUser(
    this.userId, {
    this.displayName,
    this.avatarUrl,
    this.membership,
    this.powerLevel,
  });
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

  /// When [joinRule] is 'restricted'/'knock_restricted': the space room ids
  /// whose membership grants access to this room.
  final List<String> restrictedAllowRoomIds;
  final BCMembership membership;
  final int notificationCount;
  final int highlightCount;
  final int unreadCount;
  final bool hasNewMessages;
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

  /// Server timestamp of the user's own membership event in this room (its
  /// creation or join), 0 when unknown. Only the ordering fallback for a room
  /// with no cached last event; see [sortTime].
  final int joinedAtTime;

  /// The chat-list ordering key: the last event's time, else the time the
  /// user became a member (a room just created or joined has no message yet).
  int get sortTime => latestEventTime > 0 ? latestEventTime : joinedAtTime;
  final int memberCount;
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
    this.restrictedAllowRoomIds = const [],
    this.membership = BCMembership.join,
    this.notificationCount = 0,
    this.highlightCount = 0,
    this.unreadCount = 0,
    this.hasNewMessages = false,
    this.isFavourite = false,
    this.isLowPriority = false,
    this.isArchived = false,
    this.isMarkedUnread = false,
    this.tags = const {},
    this.pinnedEventIds = const [],
    this.fullyRead,
    this.latestEvent,
    this.latestEventTime = 0,
    this.joinedAtTime = 0,
    this.memberCount = 0,
    this.typingUserIds = const [],
    this.newEvents = const [],
    this.limited = false,
    this.prevBatch,
  });

  factory BCRoom.fromJson(Map<String, dynamic> json) {
    return BCRoom(
      json['id']?.toString() ?? '',
      name: json['name']?.toString(),
      topic: json['topic']?.toString(),
      avatarUrl: json['avatar_url']?.toString(),
      canonicalAlias: json['canonical_alias']?.toString(),
      isDirectChat: json['is_direct_chat'] == true,
      isSpace: json['is_space'] == true,
      isEncrypted: json['is_encrypted'] == true,
      encryptionReported: json['is_encrypted'] is bool,
      spaceChildren: (json['space_children'] as List?)?.cast<String>() ?? [],
      joinRule: json['join_rule']?.toString(),
      restrictedAllowRoomIds:
          (json['restricted_allow_room_ids'] as List?)?.cast<String>() ?? [],
      membership: parseMembership(json['membership']?.toString()),
      notificationCount: (json['notification_count'] as num?)?.toInt() ?? 0,
      highlightCount: (json['highlight_count'] as num?)?.toInt() ?? 0,
      unreadCount: (json['unread_count'] as num?)?.toInt() ?? 0,
      hasNewMessages: json['has_new_messages'] == true,
      isFavourite: json['is_favourite'] == true,
      isLowPriority: json['is_low_priority'] == true,
      isArchived: json['is_archived'] == true,
      isMarkedUnread: json['is_marked_unread'] == true,
      tags:
          (json['tags'] as Map<String, dynamic>?)?.map(
            (k, v) => MapEntry(k, (v as num).toInt()),
          ) ??
          {},
      pinnedEventIds: (json['pinned_event_ids'] as List?)?.cast<String>() ?? [],
      fullyRead: json['fully_read']?.toString(),
      latestEvent: json['latest_event'] != null && json['latest_event'] is Map
          ? BCEvent.fromJson(json['latest_event'] as Map<String, dynamic>)
          : null,
      latestEventTime: (json['latest_event_time'] as num?)?.toInt() ?? 0,
      joinedAtTime: (json['joined_at'] as num?)?.toInt() ?? 0,
      memberCount: (json['member_count'] as num?)?.toInt() ?? 0,
      typingUserIds:
          (json['typing_user_ids'] as List?)?.cast<String>() ?? const [],
      newEvents:
          (json['new_events'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(BCEvent.fromJson)
              .toList() ??
          const [],
      limited: json['limited'] == true,
      prevBatch: json['prev_batch']?.toString(),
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
    int? joinedAtTime,
    int? memberCount,
    List<String>? typingUserIds,
    List<String>? spaceChildren,
    String? joinRule,
    List<String>? restrictedAllowRoomIds,
    List<BCEvent>? newEvents,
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
      joinedAtTime: joinedAtTime ?? this.joinedAtTime,
      memberCount: memberCount ?? this.memberCount,
      typingUserIds: typingUserIds ?? this.typingUserIds,
      newEvents: newEvents ?? const [],
      limited: limited ?? false,
      prevBatch: prevBatch,
    )..isMuted = isMuted;
  }

  @override
  bool operator ==(Object other) => other is BCRoom && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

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
  });

  /// True for an event that is never a visible message in a preview: a
  /// reaction or a redaction (of a reaction or anything else).
  bool get isInvisibleForPreview => isReaction || isRedaction;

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
      messageType: json['message_type']?.toString(),
      eventType: json['event_type']?.toString(),
      originServerTs: (json['origin_server_ts'] as num?)?.toInt() ?? 0,
      redacted: json['redacted'] == true,
      status: parseStatus(json['status']?.toString()),
      utdReason: json['utd_reason'] is String
          ? json['utd_reason'] as String
          : null,
      content: () {
        final c = json['content'] is Map
            ? json['content'] as Map<String, dynamic>
            : null;
        final top = json['redacts'];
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
