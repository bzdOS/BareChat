// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ROOM_STORE
/// purpose: Holds the merged room list for the app.
///
/// The Rust sync loop returns incremental updates (only changed rooms after
/// the first full sync). RoomStore merges those into the full list keyed by
/// room id — replace changed rooms, keep untouched ones, drop left rooms
/// (after a one-tick reconciliation grace period — see [merge]'s doc
/// comment, REQ-MISC-017).
/// Single source of truth that SyncUseCase, BareChatBackend and UI share.
// END_ROOM_STORE
import 'dart:math';

import 'package:barechat/barechat/domain/models.dart';

class RoomStore {
  /// [ownUserId] names the signed-in user, whose own messages always lift a
  /// room in the chat list (null: no message counts as own).
  RoomStore({String? Function()? ownUserId}) : _ownUserId = ownUserId;

  final String? Function()? _ownUserId;

  /// Whether [ev] lifts its room in the chat list (the "latest user-visible
  /// message" order of other Matrix clients): a message of any type other
  /// than m.notice, an encrypted event (decrypted or not), an own message of
  /// any type, the own join. Notices from others, edits, reactions,
  /// redactions and other state events do not. Only the order depends on
  /// this; the preview keeps showing the latest event.
  static bool bumpsOrder(BCEvent ev, String? ownUserId) {
    if (ev.isInvisibleForPreview) return false;
    final rel = ev.content?['m.relates_to'];
    if (rel is Map && rel['rel_type'] == 'm.replace') return false;
    final own = ownUserId != null && ev.senderId == ownUserId;
    switch (ev.eventType) {
      case 'm.room.message':
        return own || ev.messageType != 'm.notice';
      case 'm.room.encrypted':
      case 'm.sticker':
      case 'm.poll.start':
      case 'org.matrix.msc3381.poll.start':
        return true;
      case 'm.room.member':
        return own;
    }
    return false;
  }

  /// The room's sort time after [room] (this tick's reading) replaced
  /// [existing]. A bumping latest event sets it; otherwise the known value
  /// stays. A room with none yet takes its latest event's time once and keeps
  /// it, so a notice-only room does not climb with every notice.
  int _activityFor(BCRoom room, BCRoom? existing) {
    if (room.membership != BCMembership.join) return 0;
    final ev = room.latestEvent;
    if (ev != null && bumpsOrder(ev, _ownUserId?.call())) {
      return ev.originServerTs > 0 ? ev.originServerTs : room.latestEventTime;
    }
    if (existing != null && existing.activityTime > 0) {
      return existing.activityTime;
    }
    return room.latestEventTime > 0 ? room.latestEventTime : room.joinedAtTime;
  }

  final Map<String, BCRoom> _rooms = {};
  final Map<String, int> _unreadSpike = {};

  /// REQ-MISC-017: room ids whose most recent merged batch tagged them
  /// `BCMembership.leave`, not yet confirmed by a following batch that
  /// still omits them. A room lands here instead of being dropped from
  /// [_rooms] the instant a leave is seen — see [merge]'s doc comment for
  /// why, and for the exact reconciliation rule.
  final Set<String> _pendingLeave = {};

  List<BCRoom> get rooms {
    // No order is decided here: the chat list's order is the core's.
    return _rooms.values.toList();
  }

  bool get isEmpty => _rooms.isEmpty;
  int get length => _rooms.length;

  BCRoom? byId(String id) => _rooms[id];

  /// A tick whose latest event is a reaction or a redaction says nothing about
  /// the last visible message: keep the one already known.
  static bool _keepsExistingLatest(BCRoom room) =>
      (room.latestEvent == null && room.latestEventTime == 0) ||
      (room.latestEvent?.isUnpreviewable ?? false);

  /// Whether this tick says nothing about the room's order or time: no latest
  /// event, or a reaction or a redaction. A state event still counts here (an
  /// own join bumps the room, see [bumpsOrder]) although it is no preview.
  static bool _keepsExistingTime(BCRoom room) =>
      (room.latestEvent == null && room.latestEventTime == 0) ||
      (room.latestEvent?.isInvisibleForPreview ?? false);

  static BCEvent? _mergedLatest(BCRoom existing, BCRoom room) {
    if (!_keepsExistingLatest(room)) {
      final ev = room.latestEvent;
      final old = existing.latestEvent;
      // Same event as before: keep the display name already resolved for it.
      if (ev != null &&
          old != null &&
          old.id == ev.id &&
          (ev.senderName ?? '').isEmpty &&
          (old.senderName ?? '').isNotEmpty) {
        return ev.withSenderName(old.senderName);
      }
      return ev;
    }
    final old = existing.latestEvent;
    return (old == null || old.isUnpreviewable) ? null : old;
  }

  /// Records the resolved member display name on the room's latest event.
  bool setLatestSenderName(String id, String name) {
    final r = _rooms[id];
    final ev = r?.latestEvent;
    if (r == null || ev == null || ev.senderName == name) return false;
    _rooms[id] = r.copyWith(latestEvent: ev.withSenderName(name));
    return true;
  }

  /// Whether [room] has no preview yet. A room whose latest event is a
  /// reaction or a redaction has none either: the newest visible message
  /// lies deeper in the timeline.
  static bool lacksPreview(BCRoom room) =>
      room.latestEvent == null || room.latestEvent!.isUnpreviewable;

  /// Whether [visible] (newest first, previewable events only) cannot stand
  /// as [room]'s preview: it is empty, or its newest event is older than the
  /// room's known latest event time. The single rule deciding when a local
  /// cache read is not enough and the server must be asked.
  static bool previewBehind(BCRoom room, Iterable<BCEvent> visible) =>
      visible.isEmpty || visible.first.originServerTs < room.latestEventTime;

  /// Sets [ev] as the room's preview only if the room has none yet (a later
  /// sync batch with a real latest event always wins). Returns whether set.
  bool hydratePreview(String id, BCEvent ev) {
    final r = _rooms[id];
    if (r == null || !lacksPreview(r) || ev.isUnpreviewable) {
      return false;
    }
    _rooms[id] = r.copyWith(
      latestEvent: ev,
      latestEventTime: r.latestEventTime > 0
          ? r.latestEventTime
          : ev.originServerTs,
      activityTime: r.activityTime == 0 && bumpsOrder(ev, _ownUserId?.call())
          ? ev.originServerTs
          : null,
    );
    return true;
  }

  /// A join the core reported as ok: flip a still-pending invite to joined
  /// without waiting for a sync tick to deliver it (a stalled sync would keep
  /// the invite on screen indefinitely). Returns whether anything changed.
  bool markJoined(String id) {
    final r = _rooms[id];
    if (r == null || r.membership == BCMembership.join) return false;
    _rooms[id] = r.copyWith(membership: BCMembership.join);
    _pendingLeave.remove(id);
    return true;
  }

  /// The core confirmed enabling encryption: mark the room encrypted now
  /// instead of waiting for a sync tick (Matrix never reverts it).
  bool markEncrypted(String id) {
    final r = _rooms[id];
    if (r == null || (r.isEncrypted && r.encryptionReported)) return false;
    _rooms[id] = r.copyWith(isEncrypted: true);
    return true;
  }

  /// Merge an incremental (or full) sync batch into the store.
  /// Returns the full merged list.
  ///
  /// REQ-CHAT-001/009/019/035: [room.newEvents] (this tick's real timeline
  /// delta for that room — see the field's own doc comment) must be passed
  /// through explicitly on every merge, not just for a brand-new room.
  /// Before this, [BCRoom.copyWith] had no `newEvents` parameter at all, so
  /// every already-known room's merged copy silently reset it to `[]`
  /// regardless of what this tick's batch entry carried — any consumer of
  /// the merged [rooms]/[byId] (as opposed to the raw pre-merge `batch`)
  /// would never see a live new message for a room it had seen before,
  /// which is effectively every room after its first sync.
  ///
  /// REQ-MISC-017: a room tagged `BCMembership.leave` in [batch] is NOT
  /// dropped from [_rooms] this same call. Each sync tick's batch (see
  /// native/barechat_core/src/lib.rs's `resp.rooms.{joined,invited,left}`
  /// handling) only ever lists a room whose membership bucket actually
  /// changed that tick — a room that's genuinely settled (still joined,
  /// still left) simply doesn't appear in a later tick's batch at all.
  /// That asymmetry is what makes a one-tick deferral a real, sufficient
  /// reconciliation window rather than an arbitrary timer:
  ///   * First tick a room is tagged leave: it's added to [_pendingLeave]
  ///     but stays in [_rooms] (with membership now `leave`) — nothing
  ///     visibly changes for the caller-facing `leave` transition itself
  ///     it's just not yet acted on.
  ///   * If a LATER batch re-mentions that id (any membership, e.g. a
  ///     flaky moderation action or stray client-side leave getting
  ///     reversed by a rejoin), the normal per-room merge above already
  ///     refreshes it — a non-leave membership clears [_pendingLeave] for
  ///     that id, so it's never removed. A repeated `leave` tag simply
  ///     re-arms one more tick of grace, so a real, persistent leave still
  ///     always converges to removal — it just takes one extra tick, not
  ///     an unbounded amount.
  ///   * If a room already in [_pendingLeave] from a PRIOR call to [merge]
  ///     does NOT appear anywhere in this tick's [batch], that's
  ///     confirmation nothing reconciled it — it's dropped now, same as
  ///     the previous unconditional-on-leave behavior, just one tick
  ///     later.
  /// Rooms explicitly marked unread by the user are still exempted from
  /// removal entirely, same as before this fix.
  List<BCRoom> merge(List<BCRoom> batch) {
    final before = {
      for (final room in batch) room.id: _visibleSignature(_rooms[room.id]),
    };
    final result = _mergeBatch(batch);
    lastMergeChanged =
        _removedByLastMerge ||
        batch.any(
          (room) => before[room.id] != _visibleSignature(_rooms[room.id]),
        );
    return result;
  }

  /// Whether the last [merge] changed anything a list row or an open chat
  /// shows: a room added, dropped, a field a row reads, or a timeline delta
  /// (new events, a truncated tail). A round that only repeats what the store
  /// already holds (a receipt another member already had) leaves it false.
  bool lastMergeChanged = false;
  bool _removedByLastMerge = false;

  /// What a row or the open chat reads from [room], as one comparable value;
  /// null for a room the store does not hold.
  static Object? _visibleSignature(BCRoom? room) {
    if (room == null) return null;
    final ev = room.latestEvent;
    return Object.hashAll([
      room.name,
      room.topic,
      room.avatarUrl,
      room.canonicalAlias,
      room.isEncrypted,
      room.encryptionReported,
      room.isDirectChat,
      room.isSpace,
      room.unreadMerged,
      room.membership,
      room.notificationCount,
      room.highlightCount,
      room.unreadCount,
      room.hasNewMessages,
      room.isMarkedUnread,
      room.isFavourite,
      room.isLowPriority,
      room.isArchived,
      room.fullyRead,
      room.latestEventTime,
      room.activityTime,
      room.joinedAtTime,
      room.memberCount,
      room.invitedMemberCount,
      room.joinRule,
      room.ownPermissions?.canRedactOther,
      room.ownPermissions?.canRedactOwn,
      room.ownPermissions?.canManageSpaceChildren,
      room.limited,
      room.prevBatch,
      Object.hashAll(room.typingUserIds),
      Object.hashAll(room.spaceChildren),
      Object.hashAll(room.restrictedAllowRoomIds),
      Object.hashAll(room.pinnedEventIds),
      Object.hashAll(room.tags.entries.map((e) => '${e.key}=${e.value}')),
      Object.hashAll(room.newEvents.map((e) => e.id)),
      ev?.id,
      ev?.body,
      ev?.redacted,
      ev?.utdReason,
      room.latestRepeat,
    ]);
  }

  // START_REPEAT_RUN
  // purpose: the length of the run of one sender's identical messages that ends
  //   with the merged preview, carried over from the ticks before.
  // input: the room as stored (null for a new one), its batch entry, the
  //   preview after the merge.
  // output: the run length; 1 (or 0 without a preview) when nothing repeats.
  //   A capped timeline starts over: what was withheld may have broken the run.
  static int _repeatRun(BCRoom? existing, BCRoom batch, BCEvent? latest) {
    if (latest == null) return 0;
    var last = batch.limited ? null : existing?.latestEvent;
    var run = last == null ? 0 : max(existing!.latestRepeat, 1);
    final seen = <String>{?last?.id};
    for (final e in batch.newEvents) {
      if (e.eventType != 'm.room.message' || e.isUnpreviewable) continue;
      if (e.isEdited || !seen.add(e.id)) continue;
      run = last != null && _sameMessage(last, e) ? run + 1 : 1;
      last = e;
    }
    return last != null && _sameMessage(last, latest) ? run : 1;
  }
  // END_REPEAT_RUN

  static bool _sameMessage(BCEvent a, BCEvent b) =>
      (a.body?.isNotEmpty ?? false) &&
      a.body == b.body &&
      a.senderId == b.senderId &&
      a.messageType == b.messageType;

  List<BCRoom> _mergeBatch(List<BCRoom> batch) {
    _removedByLastMerge = false;
    final idsInBatch = <String>{};
    for (final room in batch) {
      idsInBatch.add(room.id);
      final existing = _rooms[room.id];
      if (existing == null) {
        _rooms[room.id] = room.copyWith(
          activityTime: _activityFor(room, null),
          newEvents: room.newEvents,
          latestRepeat: _repeatRun(null, room, room.latestEvent),
          limited: room.limited,
          prevBatch: room.prevBatch,
        );
      } else {
        // UNREAD-COUNT FIX: matrix-sdk may report 0 unread on a
        // tick that carries no new events (incremental sync). Keep the previous
        // count monotonic until the read marker (fullyRead) advances, so a
        // backlog of N doesn't collapse to the size of the last batch.
        // When the core merged the unread state itself (room.unreadMerged),
        // its values are authoritative and used verbatim, even if lower than
        // what is stored (that is a real read reset). The rule below is the
        // fallback for rows without merged_* fields (fake backends, old core).
        final coreMerged = room.unreadMerged;
        final readMarkerAdvanced = existing.fullyRead != room.fullyRead;
        final mergedNotificationCount = (coreMerged || readMarkerAdvanced)
            ? room.notificationCount
            : (room.notificationCount > existing.notificationCount
                  ? room.notificationCount
                  : existing.notificationCount);
        final mergedHasNewMessages = coreMerged
            ? room.hasNewMessages
            : readMarkerAdvanced
            ? room.hasNewMessages
            : (room.hasNewMessages || mergedNotificationCount > 0);
        _rooms[room.id] = existing.copyWith(
          name: room.name,
          topic: room.topic,
          avatarUrl: room.avatarUrl,
          // A batch entry without the field says nothing (null keeps what is
          // known), and a room once seen encrypted never reverts: Matrix has
          // no way to switch encryption off, so a later "false" is a stale
          // or incomplete reading.
          isEncrypted: room.encryptionReported
              ? (existing.isEncrypted || room.isEncrypted)
              : null,
          membership: room.membership,
          notificationCount: mergedNotificationCount,
          highlightCount: room.highlightCount,
          unreadCount: (coreMerged || readMarkerAdvanced)
              ? room.unreadCount
              : (room.unreadCount > existing.unreadCount
                    ? room.unreadCount
                    : existing.unreadCount),
          hasNewMessages: mergedHasNewMessages,
          isFavourite: room.isFavourite,
          isLowPriority: room.isLowPriority,
          isArchived: room.isArchived,
          // A tick reporting no cached last event (empty SDK cache after a
          // restart) says nothing: keep the preview hydrated from the local
          // timeline instead of erasing it and sinking the room.
          latestEvent: _mergedLatest(existing, room),
          latestRepeat: _repeatRun(
            existing,
            room,
            _mergedLatest(existing, room),
          ),
          activityTime: _activityFor(
            _keepsExistingTime(room) ? existing : room,
            existing,
          ),
          latestEventTime: _keepsExistingTime(room)
              ? existing.latestEventTime
              : room.latestEventTime,
          joinedAtTime: room.joinedAtTime > 0
              ? room.joinedAtTime
              : existing.joinedAtTime,
          memberCount: room.memberCount,
          invitedMemberCount: room.invitedMemberCount,
          typingUserIds: room.typingUserIds,
          spaceChildren: room.spaceChildren,
          joinRule: room.joinRule,
          // A tick whose power levels are not known yet carries no
          // permissions (null, not "nothing allowed"): keep what was known.
          ownPermissions: room.ownPermissions ?? existing.ownPermissions,
          restrictedAllowRoomIds: room.restrictedAllowRoomIds,
          newEvents: room.newEvents,
          // The truncation signal belongs to this tick's delta, like
          // newEvents: copyWith resets it to false/null when left out, so a
          // capped sync for an already-known room (every room after its first
          // sync) reached the chat as a complete one and its gap was never
          // paged in.
          limited: room.limited,
          prevBatch: room.prevBatch,
        );
      }
      if (room.membership == BCMembership.leave) {
        _pendingLeave.add(room.id);
      } else {
        _pendingLeave.remove(room.id);
      }
    }
    // Confirm removal only for rooms that were ALREADY pending from a
    // prior tick and got no reconciling mention (of any membership,
    // including another `leave`) in THIS tick's batch — see the doc
    // comment above. Rooms explicitly marked unread by the user are
    // exempted from removal, same as before this fix.
    final toRemove = _pendingLeave
        .where((id) => !idsInBatch.contains(id))
        .where((id) => !(_rooms[id]?.isMarkedUnread ?? false))
        .toList();
    for (final id in toRemove) {
      _rooms.remove(id);
      _pendingLeave.remove(id);
      _removedIds.add(id);
      _removedByLastMerge = true;
    }
    return rooms;
  }

  /// Marks this tick's timeline delta (`newEvents`, `limited`, `prevBatch`) as
  /// delivered: every room that still carries one is replaced by a copy with
  /// the delta cleared. Call it right after the tick was emitted. A delta is
  /// for one emission only; without this every later emission of the store
  /// (an empty tick, a preview hydration, another room's tick) handed the same
  /// events to the open chat again, which re-added anything removed locally in
  /// between (an un-reacted reaction, a deleted own message, a replaced echo).
  /// Rooms already emitted keep their own list, so listeners are unaffected.
  void consumeDeltas() {
    for (final e in _rooms.entries.toList()) {
      final r = e.value;
      if (r.newEvents.isEmpty && !r.limited && r.prevBatch == null) continue;
      _rooms[e.key] = r.copyWith();
    }
  }

  /// Rooms that [merge] confirmed as left and dropped, so a late
  /// [addMissing] cannot bring one back from a stale local-store read.
  final Set<String> _removedIds = {};

  /// Adds the rooms in [cached] that the store does not know yet and returns
  /// how many it added. A room already in the store is never touched: its data
  /// comes from a sync batch and is fresher than a local-store read. A room
  /// [merge] has dropped as left is not added back.
  ///
  /// Used for the cold-start seed from the local store. The seed read runs off
  /// the UI isolate and can finish after the first sync batch has landed; the
  /// batch lists only the rooms that changed, so ignoring a late seed would
  /// leave the list holding those few rooms and none of the others.
  int addMissing(List<BCRoom> cached) {
    var added = 0;
    for (final room in cached) {
      if (_rooms.containsKey(room.id) || _removedIds.contains(room.id)) {
        continue;
      }
      _rooms[room.id] = room;
      if (room.membership == BCMembership.leave) _pendingLeave.add(room.id);
      added++;
    }
    return added;
  }

  /// Clear everything (logout / account switch).
  void clear() {
    _rooms.clear();
    _unreadSpike.clear();
    _pendingLeave.clear();
    _removedIds.clear();
  }
}

/// The rooms of the cold-start seed, marked as joined.
///
/// `barechat_get_rooms` reads `client.joined_rooms()` from the local store, so
/// every room it returns is joined, but its JSON carries no `membership` field
/// (only a sync batch writes one) and [BCRoom.fromJson] reads a missing field as
/// [BCMembership.unknown]. A sync batch lists only the rooms that changed, so
/// every other seeded room stayed `unknown` for the whole session: the chat
/// list, which hides only invites, showed it, while everything that asks for
/// `join` (the agent's `list_rooms`, the direct-chat list, the sort) did not
/// see it. Only `unknown` is touched; a membership the core did report stays.
List<BCRoom> seededAsJoined(List<BCRoom> rooms) => [
  for (final r in rooms)
    r.membership == BCMembership.unknown
        ? r.copyWith(
            membership: BCMembership.join,
            // copyWith resets the poll-cycle fields to empty unless restated.
            newEvents: r.newEvents,
            limited: r.limited,
            prevBatch: r.prevBatch,
          )
        : r,
];

/// Aggregate a space's own unread activity with the (recursive) sum of its
/// children's — REQ-ROOM-007: unread counts propagate up to the space level,
/// so a message in a room buried inside a space shows up as unread on the
/// space's own row too, not just on that child room.
///
/// [allRooms] should be the full known room list (space children not locally
/// known — e.g. not joined — simply contribute nothing, matching how a
/// room's own unread state only exists once you're in it). Cycle-safe: a
/// nested-space cycle (A's child is B, B's child is A) is only ever counted
/// once per room.
int aggregatedNotificationCount(
  BCRoom space,
  List<BCRoom> allRooms, [
  Set<String>? seen,
]) {
  final visited = seen ?? <String>{};
  if (visited.contains(space.id)) return 0;
  visited.add(space.id);
  var total = space.notificationCount;
  for (final childId in space.spaceChildren) {
    if (visited.contains(childId)) continue;
    BCRoom? child;
    for (final r in allRooms) {
      if (r.id == childId) {
        child = r;
        break;
      }
    }
    if (child == null) continue;
    total += child.isSpace
        ? aggregatedNotificationCount(child, allRooms, visited)
        : child.notificationCount;
  }
  return total;
}

/// Same aggregation as [aggregatedNotificationCount] but for the boolean
/// "has any unread activity" flag (used where a room has unread messages
/// that don't carry a notification count, e.g. manually marked-unread).
bool aggregatedHasUnread(
  BCRoom space,
  List<BCRoom> allRooms, {
  Set<String> manuallyUnread = const {},
  Set<String>? seen,
}) {
  final visited = seen ?? <String>{};
  if (visited.contains(space.id)) return false;
  visited.add(space.id);
  if (space.hasNewMessages || manuallyUnread.contains(space.id)) return true;
  for (final childId in space.spaceChildren) {
    if (visited.contains(childId)) continue;
    BCRoom? child;
    for (final r in allRooms) {
      if (r.id == childId) {
        child = r;
        break;
      }
    }
    if (child == null) continue;
    if (child.isSpace) {
      if (aggregatedHasUnread(
        child,
        allRooms,
        manuallyUnread: manuallyUnread,
        seen: visited,
      ))
        return true;
    } else if (child.hasNewMessages || manuallyUnread.contains(child.id)) {
      return true;
    }
  }
  return false;
}

/// REQ-FIND-009 (#2788): every room id that is a child of *some* space in
/// [allRooms] — i.e. appears in any space room's [BCRoom.spaceChildren].
/// These rooms have their own dedicated entry point (tap the space to open
/// BCSpaceBrowser, see chat_list.dart's `context.push('/bc/spaces/...')`),
/// so the flat "All" chat-list filter excludes them rather than listing
/// every space's rooms twice.
Set<String> spaceChildRoomIds(List<BCRoom> allRooms) {
  final ids = <String>{};
  for (final room in allRooms) {
    if (room.isSpace) ids.addAll(room.spaceChildren);
  }
  return ids;
}
