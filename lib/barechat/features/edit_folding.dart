// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart'
    show RustSdkBackend;
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';

/// START_APPLY_EDITS
/// purpose: Fold every `m.replace` event in [events] into the message it
///   edits: that target keeps its id, sender, position and event type, takes
///   the replacement's `m.new_content` as its body/msgtype and keeps the
///   replacement as `content.m.new_content` (which is what makes
///   [BCEvent.isEdited] true), and the replacement event itself is dropped
///   from the returned list. With several replacements of one target the
///   newest wins; a replacement from a sender other than the target's is
///   ignored (and dropped); a replacement without `formatted_body` clears
///   the target's formatted body.
/// intent: One `m.replace` event is not a second message — Matrix clients
///   render it as the edited state of its target. The client used to keep
///   both, so every edit showed up twice: the original's local echo (marked
///   edited in place) plus the sync-delivered replacement right next to it.
///   The rule lives here rather than in the view so every list entry point —
///   sync merge, first page, older page, capped-sync backfill — collapses
///   edits the same way. Order-independent: the replacement may precede its
///   target in a newest-first `/messages` page. A replacement whose target is
///   absent is dropped: it carries no message of its own, and the original
///   pages in later carrying no edit marker.
/// input: events — the timeline in this file's newest-first convention.
/// output: the same list with edits applied; the same list instance when it
///   holds no replacement events at all.
/// sideEffects: none (pure).
List<BCEvent> applyEdits(
  List<BCEvent> events, {
  bool? eraseLocal,
  String? myUserId,
  bool encryptedRoom = false,
}) {
  final eraseOthers = eraseLocal ?? AppState().boolOf(SettingKeys.allowErase);
  // Own edits never keep history; allowErase only governs others' edits.
  bool keepHistoryFor(BCEvent e) =>
      !eraseOthers && !(myUserId != null && e.senderId == myUserId);
  Map<String, dynamic>? newContentOf(BCEvent e) {
    final relatesTo = e.content?['m.relates_to'];
    if (relatesTo is! Map || relatesTo['rel_type'] != 'm.replace') return null;
    final newContent = e.content?['m.new_content'];
    if (newContent is Map<String, dynamic>) return newContent;
    if (newContent is Map) return Map<String, dynamic>.from(newContent);
    // A replacement without `m.new_content` still carries the new body/type
    // on itself (older clients); fall back to that.
    return {
      if (e.body != null) 'body': e.body,
      if (e.messageType != null) 'msgtype': e.messageType,
    };
  }

  final senderOf = {for (final e in events) e.id: e.senderId};
  // What only an encrypted replacement may change: a message that came
  // encrypted, readable or not, or any one in an encrypted room not known to
  // have come in clear.
  final sealed = {
    for (final e in events)
      if (!e.arrivedPlain &&
          (encryptedRoom ||
              e.wasEncrypted ||
              e.utdReason != null ||
              e.eventType == 'm.room.encrypted'))
        e.id,
  };
  final replacements = <String, Map<String, dynamic>>{};
  final replacementTs = <String, int>{};
  final versions = <String, List<Map<String, dynamic>>>{};
  var hasReplace = false;
  for (final e in events) {
    final newContent = newContentOf(e);
    if (newContent == null) continue;
    hasReplace = true;
    final relatesTo = e.content?['m.relates_to'];
    final targetId = relatesTo is Map
        ? relatesTo['event_id']?.toString()
        : null;
    if (targetId == null) continue;
    // Only the target's own sender may edit it; others are ignored.
    if (senderOf[targetId] != e.senderId) continue;
    if (e.arrivedPlain && sealed.contains(targetId)) continue;
    // The list is newest-first, so the first replacement seen wins unless a
    // later one carries a strictly larger timestamp.
    final ts = e.originServerTs ?? 0;
    versions.putIfAbsent(targetId, () => []).add({
      'id': e.id,
      'body': newContent['body']?.toString() ?? e.body ?? '',
      'ts': ts,
    });
    final seen = replacementTs[targetId];
    if (seen != null && ts <= seen) continue;
    replacements[targetId] = newContent;
    replacementTs[targetId] = ts;
  }
  if (!hasReplace) return events;

  final out = <BCEvent>[];
  for (final e in events) {
    if (newContentOf(e) != null) continue;
    final newContent = replacements[e.id];
    if (newContent == null) {
      out.add(e);
      continue;
    }
    // local-history: keep every version (original first) unless erase is on.
    List<Map<String, dynamic>>? history;
    if (keepHistoryFor(e)) {
      history = e.editHistory;
      if (history.isEmpty) {
        history = [
          {'id': e.id, 'body': e.body ?? '', 'ts': e.originServerTs},
        ];
      }
      final known = {for (final h in history) h['id']};
      final unseen = [
        for (final v in versions[e.id] ?? const <Map<String, dynamic>>[])
          if (!known.contains(v['id'])) v,
      ];
      // Oldest edit first: the core's order (barechat_order_events); the
      // entry id is the position, so two edits with one id both stay.
      final fresh = unseen.isEmpty
          ? unseen
          : [
              for (final i in RustSdkBackend.orderEvents([
                for (var i = 0; i < unseen.length; i++)
                  {'id': '$i', 'ts': unseen[i]['ts']},
              ])['']!)
                unseen[int.parse(i)],
            ];
      history = [...history, ...fresh];
    }
    out.add(
      BCEvent(
        e.id,
        senderId: e.senderId,
        senderName: e.senderName,
        body: newContent['body']?.toString() ?? e.body,
        formattedBody: newContent['formatted_body']?.toString(),
        messageType: newContent['msgtype']?.toString() ?? e.messageType,
        eventType: e.eventType,
        wasEncrypted: e.wasEncrypted,
        arrivedPlain: e.arrivedPlain,
        stateKey: e.stateKey,
        replacesState: e.replacesState,
        originServerTs: e.originServerTs,
        redacted: e.redacted,
        status: e.status,
        content: {
          ...?e.content,
          'm.new_content': newContent,
          'x_edit_history': ?history,
        }..removeWhere((k, _) => history == null && k == 'x_edit_history'),
      ),
    );
  }
  return out;
}

/// END_APPLY_EDITS
