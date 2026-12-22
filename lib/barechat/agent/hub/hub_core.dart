// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_core.dart
// purpose: The app side of the hub inside the core: opens it in the app's own
//   data on first use and carries rooms, view, actions, join, sync and status.
// intent: no account, server address or external program. The same calls serve
//   the hub page and the agent's tools on every platform.
// contract: every core export answers `{"ok": value}` or `{"error": text}`; an
//   error becomes [HubError]. An invitation never reaches a log or an error.
// END_AI_HEADER

import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Runs one core export and returns its JSON envelope.
typedef HubInvoke = Future<String> Function(String symbol, List<String> args);

class HubError implements Exception {
  final String message;
  const HubError(this.message);
  @override
  String toString() => message;
}

/// One project room of the hub.
class HubRoom {
  final String id;
  final String slug;
  final String name;
  const HubRoom(this.id, this.slug, this.name);
}

/// The sync state; [done] of [total] while a join loads the hub.
class HubSyncState {
  /// `offline`, `synced` or `syncing`.
  final String state;
  final int? done;
  final int? total;

  /// The hub is joined to a fleet and holds changes not yet sent to it.
  final bool unsent;
  const HubSyncState(this.state, {this.done, this.total, this.unsent = false});

  int? get percent {
    final d = done, t = total;
    if (d == null || t == null || t <= 0) return null;
    return (d * 100 ~/ t).clamp(0, 100);
  }
}

class HubCore {
  HubCore({HubInvoke? invoke, Future<String> Function()? directory})
    : _invoke = invoke ?? RustSdkBackend.hubCall,
      _directory = directory ?? _appHubDirectory;

  /// The one hub of the process; a test puts its own here.
  static HubCore instance = HubCore();

  static const joinedPref = 'barechat.hub.joined';
  static const unsentPref = 'barechat.hub.unsent';

  static const _writes = {'task_add', 'task_set', 'report'};

  final HubInvoke _invoke;
  final Future<String> Function() _directory;
  Future<void>? _opening;

  /// Counts writes: a sync that a write overtook does not clear the unsent mark.
  int _written = 0;

  static Future<String> _appHubDirectory() async =>
      '${(await getApplicationSupportDirectory()).path}/hub';

  // START_HUB_CORE_ASK
  /// purpose: one export, its envelope opened.
  Future<Object?> _ask(String symbol, [List<String> args = const []]) async {
    final Object? envelope;
    try {
      envelope = jsonDecode(await _invoke(symbol, args));
    } catch (e) {
      // A core built without the hub has no such symbol.
      AgentLog.error('HubCore', 'hub_core_call_failed', cause: symbol);
      throw HubError('$symbol: ${e.runtimeType}');
    }
    if (envelope is Map && envelope.containsKey('ok')) return envelope['ok'];
    final error = envelope is Map ? envelope['error'] : null;
    throw HubError('${error ?? '$symbol: no answer'}');
  }
  // END_HUB_CORE_ASK

  // START_HUB_CORE_OPEN
  /// purpose: open (or make) the hub on first use; a failed open is tried again.
  Future<void> _ensureOpen() => _opening ??= _open();

  Future<void> _open() async {
    try {
      await _ask('barechat_hub_open', [await _directory()]);
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }
  // END_HUB_CORE_OPEN

  Future<List<HubRoom>> rooms() async {
    await _ensureOpen();
    final list = await _ask('barechat_hub_rooms');
    return [
      if (list is List)
        for (final r in list.whereType<Map>())
          HubRoom('${r['id']}', '${r['slug']}', '${r['name']}'),
    ];
  }

  /// The view package of one room.
  Future<Map<String, dynamic>> view(String roomId) async {
    await _ensureOpen();
    final view = await _ask('barechat_hub_view', [roomId]);
    if (view is! Map<String, dynamic>) throw const HubError('no view');
    return view;
  }

  // START_HUB_CORE_CALL_ACTION
  /// purpose: one hub action; a write of a joined hub is marked unsent and a
  ///   sync is started for it without holding the caller.
  Future<Object?> call(String action, Map<String, Object?> args) async {
    await _ensureOpen();
    final result = await _ask('barechat_hub_call', [action, jsonEncode(args)]);
    if (_writes.contains(action) && await isJoined()) {
      _written++;
      await (await SharedPreferences.getInstance()).setBool(unsentPref, true);
      unawaited(trySync());
    }
    return result;
  }
  // END_HUB_CORE_CALL_ACTION

  Future<bool> isJoined() async =>
      (await SharedPreferences.getInstance()).getBool(joinedPref) ?? false;

  // START_HUB_CORE_JOIN
  /// purpose: connect a fleet hub from its invitation and load it; [status]
  ///   answers the progress meanwhile.
  /// intent: the invitation holds keys, so it is cut out of the core's error.
  Future<void> join(String invite) async {
    await _ensureOpen();
    try {
      await _ask('barechat_hub_join', [invite]);
    } on HubError catch (e) {
      throw HubError(scrubInvite(e.message, invite));
    }
    await (await SharedPreferences.getInstance()).setBool(joinedPref, true);
  }

  static String scrubInvite(String text, String invite) {
    final secrets = <String>{invite, invite.trim()};
    void collect(Object? v) {
      if (v is Map) v.values.forEach(collect);
      if (v is List) v.forEach(collect);
      if (v is String && v.length >= 6) secrets.add(v);
    }

    try {
      collect(jsonDecode(invite));
    } on FormatException {
      secrets.addAll(invite.split(RegExp(r'\s+')).where((w) => w.length >= 6));
    }
    var out = text;
    final longestFirst = secrets.where((s) => s.isNotEmpty).toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final secret in longestFirst) {
      out = out.replaceAll(secret, '…');
    }
    return out;
  }
  // END_HUB_CORE_JOIN

  // START_HUB_CORE_SYNC
  /// purpose: synchronise; the unsent mark goes only when the core says synced
  ///   and nothing was written while it ran.
  Future<void> sync() async {
    await _ensureOpen();
    final before = _written;
    final state = await _ask('barechat_hub_sync');
    if (state is Map && state['state'] == 'synced' && before == _written) {
      await (await SharedPreferences.getInstance()).setBool(unsentPref, false);
    }
  }

  /// [sync] for callers that only need the state to catch up.
  Future<void> trySync() async {
    try {
      await sync();
    } on HubError catch (e) {
      AgentLog.error('HubCore', 'hub_sync_failed', cause: e);
    }
  }
  // END_HUB_CORE_SYNC

  Future<HubSyncState> status() async {
    await _ensureOpen();
    final s = await _ask('barechat_hub_status');
    final map = s is Map ? s : const {};
    final prefs = await SharedPreferences.getInstance();
    return HubSyncState(
      '${map['state'] ?? 'offline'}',
      done: (map['done'] as num?)?.toInt(),
      total: (map['total'] as num?)?.toInt(),
      unsent: prefs.getBool(unsentPref) ?? false,
    );
  }
}
