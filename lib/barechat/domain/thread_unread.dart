// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: REQ-CHAT-058 — what a thread root shows about its thread: how many
///   replies it has, which one is the newest and how many of them the user has
///   not seen yet. Counted PER THREAD, never from the room's unread state.
import 'dart:convert';

import 'package:barechat/barechat/domain/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// purpose: The number of replies a thread root shows: the server's bundled
///   count when it is larger than what is loaded (replies older than the
///   loaded window are still replies), else the loaded count.
/// input: root - the thread root; loaded - the replies of it already in memory.
int threadReplyCountOf(BCEvent root, List<BCEvent> loaded) {
  final bundled = root.threadSummaryCount ?? 0;
  return bundled > loaded.length ? bundled : loaded.length;
}

/// purpose: The newest reply of a thread for the summary row's sender and body
///   preview: the newest of the loaded replies and the bundled `latest_event`.
/// output: null when neither exists.
BCEvent? threadLastReplyOf(BCEvent root, List<BCEvent> loaded) {
  var best = loaded.isEmpty ? null : loaded.last;
  final bundled = root.threadSummaryLatest;
  if (bundled != null &&
      bundled.id.isNotEmpty &&
      (best == null || bundled.originServerTs >= best.originServerTs)) {
    best = bundled;
  }
  return best;
}

// START_THREAD_SHEET_ROOTS
/// purpose: The one loaded-thread-reply relation shared by the room
///   subtitle counter and the thread-list sheet: an event is a thread
///   reply when its real `m.thread` relation names a root
///   ([BCEvent.threadRelationRootId]) — the same predicate
///   `groupThreadReplies` groups by. A plain quote reply
///   (`m.in_reply_to` only) is not a thread reply and must not inflate
///   either surface.
/// input: events - the loaded timeline events.
/// output: how many of them are thread replies.
int loadedThreadReplyCount(List<BCEvent> events) =>
    events.where((e) => e.threadRelationRootId != null).length;

/// purpose: The thread roots the thread-list sheet shows, one per root:
///   every root named by a loaded reply, plus every loaded event that is
///   itself a thread root (loaded replies of it, or a bundled summary
///   count) — including roots whose own event is not in the loaded
///   timeline at all. Order is first appearance in [events] (the timeline
///  order the sheet has always kept), so a root enters at its newest
///   loaded reply when the root itself is older than the loaded window.
/// input: events - the loaded timeline events; grouped - the same events
///   grouped by thread root (see `groupThreadReplies`).
/// output: root event ids, each once, in first-appearance order.
List<String> threadSheetRootIds(
  List<BCEvent> events,
  Map<String, List<BCEvent>> grouped,
) {
  final seen = <String>{};
  final ids = <String>[];
  void consider(String? id) {
    if (id != null && id.isNotEmpty && seen.add(id)) ids.add(id);
  }

  for (final e in events) {
    consider(e.threadRelationRootId);
    if ((grouped[e.id]?.isNotEmpty ?? false) ||
        (e.threadSummaryCount ?? 0) > 0) {
      consider(e.id);
    }
  }
  return ids;
}

/// purpose: The root event a `getEvent` answer carries, for a root that
///   is not in the loaded timeline. The core's get-event answer is the
///   minimal `{event_id, body, sender}` shape (room_events.rs), not a
///   full timeline event, so the root is built from those fields alone —
///   enough to title the sheet row and head the thread view, whose
///   replies are fetched by root id separately.
/// input: json - the get-event answer, null on a failed fetch; rootId -
///   the id the caller asked for.
/// output: the root event, or null when there is no usable answer (no
///   answer, an `error` answer, or undecodable JSON).
BCEvent? threadRootFromGetEventJson(String? json, String rootId) {
  if (json == null || json.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } catch (_) {
    return null;
  }
  if (decoded is! Map || decoded.containsKey('error')) return null;
  final body = decoded['body']?.toString();
  return BCEvent(
    decoded['event_id']?.toString().isNotEmpty == true
        ? decoded['event_id'].toString()
        : rootId,
    senderId: decoded['sender']?.toString() ?? decoded['sender_id']?.toString(),
    body: body,
    messageType: body != null && body.isNotEmpty ? 'm.text' : null,
    eventType: 'm.room.message',
    content: body != null && body.isNotEmpty
        ? {'body': body, 'msgtype': 'm.text'}
        : null,
  );
}

// END_THREAD_SHEET_ROOTS

/// purpose: Replies of one thread the user has not seen.
/// input: total - [threadReplyCountOf]; seen - the reply count recorded when
///   the user last had the thread open, null when it never was; participated -
///   the server says the user took part (their own replies are not news).
int threadUnreadCountOf({
  required int total,
  required int? seen,
  required bool participated,
}) {
  if (seen == null) return participated ? 0 : total;
  final n = total - seen;
  return n > 0 ? n : 0;
}

/// purpose: The reply count of each thread at the moment its screen was last
///   open, kept across restarts. This is the per-thread read position the
///   unread count is measured against.
class ThreadSeen {
  ThreadSeen._();

  static const _prefsKey = 'thread_seen_counts';
  static Map<String, int> _counts = {};
  static bool _loaded = false;

  /// Reads the stored counts once per process; later calls return at once.
  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (raw != null) {
        final data = jsonDecode(raw);
        if (data is Map) {
          _counts = {
            for (final e in data.entries)
              if (e.value is num) e.key.toString(): (e.value as num).toInt(),
            ..._counts,
          };
        }
      }
    } catch (_) {
      // A damaged store only loses read positions.
    }
    _loaded = true;
  }

  /// The recorded count of [rootId], or null when the thread was never opened.
  static int? seenCount(String rootId) => _counts[rootId];

  /// Records that the thread of [rootId] was seen with [count] replies.
  static Future<void> markSeen(String rootId, int count) async {
    final prev = _counts[rootId];
    if (prev != null && prev >= count) return;
    _counts[rootId] = count;
    try {
      await (await SharedPreferences.getInstance()).setString(
        _prefsKey,
        jsonEncode(_counts),
      );
    } catch (_) {}
  }

  /// Forgets everything held in memory (tests).
  static void resetForTest() {
    _counts = {};
    _loaded = false;
  }
}
