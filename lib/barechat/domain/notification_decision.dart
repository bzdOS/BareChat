// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// purpose: What the account's push rules say about one event, as the core
///   evaluates them: [notify] (some rule asks for a notification), [highlight]
///   (the rule carries the highlight tweak: a mention or keyword) and [sound]
///   (the sound tweak's name, null when none).
class EventNotifyActions {
  const EventNotifyActions({
    required this.notify,
    required this.highlight,
    this.sound,
  });

  final bool notify;
  final bool highlight;
  final String? sound;

  /// purpose: Read the core's `{notify, highlight, sound}` answer; null for an
  ///   answer that carries an error or no `notify` flag.
  static EventNotifyActions? fromJson(Object? json) {
    if (json is! Map || json['error'] != null || json['notify'] is! bool) {
      return null;
    }
    return EventNotifyActions(
      notify: json['notify'] as bool,
      highlight: json['highlight'] == true,
      sound: json['sound'] is String ? json['sound'] as String : null,
    );
  }
}

/// purpose: A backend whose core can evaluate the account's real push rules
///   for one event. Kept apart from [MatrixBackend] (as [LocalMembersSource]
///   is) so a backend without it still satisfies the contract; such a backend
///   is judged by the fallback in [shouldNotifyRoomEvent].
abstract interface class EventNotifyActionsSource {
  /// purpose: The push-rule verdict for [eventId] in [roomId]; throws when the
  ///   core cannot tell (event or room unknown, push context incomplete).
  Future<EventNotifyActions> eventNotifyActions(String roomId, String eventId);
}

/// purpose: Whether an incoming event notifies, from the account's push rules
///   as the core evaluates them for exactly this event (mute, mentions-only,
///   other clients' rules and keyword rules are all rules in that set).
///
/// When the core cannot answer (the call throws, or [backend] cannot evaluate
/// at all) the verdict falls back to notifying only for a direct chat or a
/// highlighted event, and the reason is logged through [log]: a missed mention
/// or DM is worse than one extra group notification, but a failing core must
/// not turn every group message into a notification either.
Future<bool> shouldNotifyRoomEvent(
  MatrixBackend backend,
  String roomId, {
  required String? eventId,
  required bool highlight,
  required bool isDirect,
  bool isNotice = false,
  void Function(String line)? log,
}) async {
  String reason;
  if (eventId == null || eventId.isEmpty) {
    reason = 'event has no id';
  } else if (backend is! EventNotifyActionsSource) {
    reason = 'backend cannot evaluate push rules';
  } else {
    try {
      return (await (backend as EventNotifyActionsSource).eventNotifyActions(
        roomId,
        eventId,
      )).notify;
    } catch (e) {
      reason = 'core push-rule evaluation failed: $e';
    }
  }
  // A service message (m.notice) never notifies, core or no core: the
  // account's default rules suppress it.
  final verdict = !isNotice && (isDirect || highlight);
  (log ?? debugPrint)(
    'notify decision for $roomId fell back to ${verdict ? 'notify' : 'silent'} '
    '(direct=$isDirect, highlight=$highlight): $reason',
  );
  return verdict;
}

const _mutedPrefix = 'muted_';
const _mentionsPrefix = 'mentions_only_';

/// purpose: One-time move of the old local per-room mute / mentions-only flags
/// to the server push rules, which are the only source of truth now.
///
/// For every room id with a local `muted_<id>` or `mentions_only_<id>` set to
/// true (mute wins when both are): ask the core for the room's mode; write the
/// local mode through `setRoomNotificationMode` only when the server mode is
/// still the default (null); remove the local keys only after a successful
/// write. A failed read or write keeps the keys, so the next start retries.
/// When the server already has a mode of its own it wins: nothing is written
/// and the stale local keys are removed, otherwise a later reset of the server
/// rule to the default would resurrect the old local choice.
Future<void> migrateLocalNotificationModes(
  SharedPreferences prefs,
  MatrixBackend backend,
) async {
  final local = <String, String>{}; // room id -> 'mute' | 'mentions'
  for (final key in prefs.getKeys()) {
    if (key.startsWith(_mutedPrefix) && prefs.getBool(key) == true) {
      final id = key.substring(_mutedPrefix.length);
      if (id.startsWith('!')) local[id] = 'mute';
    }
  }
  for (final key in prefs.getKeys()) {
    if (key.startsWith(_mentionsPrefix) && prefs.getBool(key) == true) {
      final id = key.substring(_mentionsPrefix.length);
      if (id.startsWith('!')) local.putIfAbsent(id, () => 'mentions');
    }
  }
  for (final e in local.entries) {
    try {
      final serverMode = await backend.getRoomNotificationMode(e.key);
      if (serverMode == null) {
        await backend.setRoomNotificationMode(e.key, e.value);
      }
    } catch (_) {
      continue; // keep the local keys, retry on the next start
    }
    await prefs.remove('$_mutedPrefix${e.key}');
    await prefs.remove('$_mentionsPrefix${e.key}');
  }
}
