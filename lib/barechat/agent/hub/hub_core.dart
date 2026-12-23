// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_core.dart
// purpose: The app side of the hub inside the core: opens it in the app's own
//   data on first use and carries rooms, view, actions, join, sync and status.
// intent: no account, server address or external program. The same calls serve
//   the hub page and the agent's tools on every platform. The core seals the
//   hub's device key with a key kept in the secure storage under the hub
//   directory: one per app, no account.
// contract: every core export answers `{"ok": value}` or `{"error": text}`; an
//   error becomes [HubError]. An invitation or the storage key never reaches a
//   log or an error.
// END_AI_HEADER

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:path_provider/path_provider.dart';

/// Runs one core export and returns its JSON envelope.
typedef HubInvoke = Future<String> Function(String symbol, List<String> args);

class HubError implements Exception {
  final String message;
  const HubError(this.message);
  @override
  String toString() => message;
}

/// The hub's device key lies in the open although the core was given a key to
/// seal it with.
class HubKeyNotSealed extends HubError {
  const HubKeyNotSealed()
    : super('the hub did not seal the device key; the connection is not usable');
}

/// The secure storage did not give the hub's key. Nothing on disk changed: a
/// connection stays, and the next use asks again.
class HubKeyUnavailable extends HubError {
  const HubKeyUnavailable()
    : super(
        'the hub key is unavailable from secure storage; the hub connection '
        'is kept',
      );
}

/// One project room of the hub; [open] tasks in it when the core counts them.
class HubRoom {
  final String id;
  final String slug;
  final String name;
  final int? open;

  /// Unix seconds of the room's newest record.
  final int? at;
  const HubRoom(this.id, this.slug, this.name, {this.open, this.at});
}

/// The sync state; [done] of [total] while a join loads the hub.
class HubSyncState {
  /// `offline`, `synced` or `syncing`.
  final String state;
  final int? done;
  final int? total;

  /// The hub is connected to a fleet.
  final bool joined;

  /// The hub holds changes not yet sent to the fleet.
  final bool unsent;

  /// Why the fleet node refused the changes; null while it takes them.
  final String? refusal;

  /// The repository no longer takes this device's key.
  final bool revoked;

  /// Which hub plugin draws the views, `"<from> <version>"`; a change means the
  /// views already read are another plugin's.
  final String plugin;
  const HubSyncState(
    this.state, {
    this.done,
    this.total,
    this.joined = false,
    this.unsent = false,
    this.refusal,
    this.revoked = false,
    this.plugin = '',
  });

  int? get percent {
    final d = done, t = total;
    if (d == null || t == null || t <= 0) return null;
    return (d * 100 ~/ t).clamp(0, 100);
  }
}

class HubCore {
  HubCore({
    HubInvoke? invoke,
    Future<String> Function()? directory,
    StoreKeyService? keys,
    bool Function()? noKeyring,
    this.keyBudget = kStoreKeyBudget,
  }) : _invoke = invoke ?? RustSdkBackend.hubCall,
       _directory = directory ?? _appHubDirectory,
       _givenKeys = keys,
       _noKeyring = noKeyring ?? (() => linuxWithoutSessionBus);

  /// The one hub of the process; a test puts its own here.
  static HubCore instance = HubCore();

  static const _writes = {'task_add', 'task_set', 'report'};

  final HubInvoke _invoke;
  final Future<String> Function() _directory;
  final StoreKeyService? _givenKeys;
  late final StoreKeyService _keys = _givenKeys ?? StoreKeyService();
  final bool Function() _noKeyring;

  /// How long the secure storage is waited for.
  final Duration keyBudget;
  /// The open hub was given a storage key.
  bool _sealing = false;
  Future<void>? _opening;

  /// Open tasks of the whole hub as last read; null until the rooms were.
  final ValueNotifier<int?> openTasks = ValueNotifier(null);

  /// The one sync in flight; [_changed] asks it for one more round.
  Future<void>? _syncing;
  bool _changed = false;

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

  /// intent: a key is made only for a hub whose device key is not sealed yet; a
  ///   new one could never open a sealed key. Without secure storage the hub
  ///   does what the message store does: it is not opened, except unencrypted on
  ///   a Linux session that has no keyring at all.
  Future<void> _open() async {
    try {
      final dir = await _directory();
      try {
        var key = await _keys.existing(dir, budget: keyBudget);
        if (key == null) {
          if (await _sealed(dir)) {
            AgentLog.error('HubCore', 'hub_key_unavailable', cause: 'absent');
            throw const HubKeyUnavailable();
          }
          key = await _keys.obtain(dir, budget: keyBudget);
        }
        await _openWith(dir, key);
      } on StoreKeyUnavailableException catch (e) {
        AgentLog.error('HubCore', 'hub_key_unavailable', cause: e);
        if (!_noKeyring() || e.timedOut || await _sealed(dir)) {
          throw const HubKeyUnavailable();
        }
        AgentLog.error('HubCore', 'hub_key_stored_unencrypted', cause: e);
      }
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  /// The core takes an empty [key] as "there is no secure storage".
  Future<void> _openWith(String dir, String key) async {
    _sealing = false;
    try {
      await _ask('barechat_hub_open', [dir, key]);
    } on HubError catch (e) {
      if (key.isEmpty) rethrow;
      throw HubError(e.message.replaceAll(key, '…'));
    }
    _sealing = key.isNotEmpty;
    await _checkSealed();
  }

  /// A core that was given a key and keeps the device key in the open is an
  /// error, never a working connection. A hub that has not joined holds no
  /// device key yet, so there is nothing to ask of it.
  Future<void> _checkSealed() async {
    if (!_sealing) return;
    final status = await _ask('barechat_hub_status');
    if (status is Map &&
        status['joined'] == true &&
        status['key_storage'] != 'sealed') {
      AgentLog.error('HubCore', 'hub_key_not_sealed');
      throw const HubKeyNotSealed();
    }
  }

  /// Whether the hub's device key is sealed. Opening without a key changes
  /// nothing on disk, and the core opens again once it gets one.
  Future<bool> _sealed(String dir) async {
    await _openWith(dir, '');
    final status = await _ask('barechat_hub_status');
    return status is Map && status['key_storage'] == 'sealed';
  }
  // END_HUB_CORE_OPEN

  // START_HUB_CORE_FORGET
  /// purpose: remove the hub from this device: the core lets go of it, then its
  ///   directory, the node name beside it and its key are removed.
  /// intent: for the full reset of local data only; signing out of an account
  ///   keeps all of it. A core or a secure storage that fails here does not
  ///   stop a reset; a directory that cannot be deleted does.
  /// sideEffects: closes the hub, deletes files and the secure-storage entry.
  Future<void> forgetLocal() async {
    final dir = await _directory();
    try {
      await _ask('barechat_hub_close').timeout(const Duration(seconds: 5));
    } catch (e) {
      AgentLog.error('HubCore', 'hub_close_failed', cause: e.runtimeType);
    }
    _opening = null;
    final hub = Directory(dir);
    if (hub.existsSync()) await hub.delete(recursive: true);
    final node = File('$dir.node');
    if (node.existsSync()) await node.delete();
    try {
      await _keys.forget(dir).timeout(keyBudget);
    } catch (e) {
      AgentLog.error('HubCore', 'hub_key_not_dropped', cause: e.runtimeType);
    }
  }
  // END_HUB_CORE_FORGET

  /// Whether an open hub holds changes not yet sent. The hub is not opened for
  /// the question, and a core slow to answer counts as "no".
  Future<bool> unsentIfOpen() async {
    try {
      final status = await _ask(
        'barechat_hub_status',
      ).timeout(const Duration(seconds: 1));
      return status is Map && _unsent(status['unsent']);
    } catch (_) {
      return false;
    }
  }

  static bool _unsent(Object? v) => v == true || (v is num && v > 0);

  Future<List<HubRoom>> rooms() async {
    await _ensureOpen();
    final list = await _ask('barechat_hub_rooms');
    final rooms = [
      if (list is List)
        for (final r in list.whereType<Map>())
          HubRoom(
            '${r['id']}',
            '${r['slug']}',
            '${r['name']}',
            open: (r['open'] as num?)?.toInt(),
            at: (r['at'] as num?)?.toInt(),
          ),
    ];
    if (rooms.any((r) => r.open != null)) {
      openTasks.value = rooms.fold<int>(0, (n, r) => n + (r.open ?? 0));
    }
    // The core's order (newest first), the rooms with nothing open at the end.
    return [
      ...rooms.where((r) => r.open != 0),
      ...rooms.where((r) => r.open == 0),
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
  /// purpose: one hub action; after a write a sync of a joined hub is started
  ///   without holding the caller.
  Future<Object?> call(String action, Map<String, Object?> args) async {
    await _ensureOpen();
    final result = await _ask('barechat_hub_call', [action, jsonEncode(args)]);
    if (_writes.contains(action)) unawaited(_syncIfJoined());
    return result;
  }

  Future<void> _syncIfJoined() async {
    try {
      if (!(await status()).joined) return;
      // A round already running may have left before this write.
      _changed = true;
      await sync();
    } on HubError catch (e) {
      AgentLog.error('HubCore', 'hub_sync_failed', cause: e);
    }
  }
  // END_HUB_CORE_CALL_ACTION

  // START_HUB_CORE_JOIN
  /// purpose: connect a fleet hub by its connection code and load it; [status]
  ///   answers the progress meanwhile.
  /// intent: the code holds a key, so it is cut out of the core's error.
  Future<void> join(String invite) async {
    await _ensureOpen();
    try {
      await _ask('barechat_hub_join', [invite]);
    } on HubError catch (e) {
      throw HubError(scrubInvite(e.message, invite));
    }
    await _checkSealed();
  }

  static String scrubInvite(String text, String invite) {
    final secrets = <String>{invite, invite.trim()};
    void collect(Object? v) {
      if (v is Map) v.values.forEach(collect);
      if (v is List) v.forEach(collect);
      if (v is String && v.length >= 6) secrets.add(v);
      // a key is quoted by the line too
      if (v is String && v.contains('\n')) {
        secrets.addAll(v.split('\n').where((l) => l.length >= 16));
      }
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
  /// purpose: synchronise with the fleet; [status] tells what came of it.
  /// intent: one call to the core at a time: on a slow link a second one would
  ///   only queue another isolate. A caller meanwhile waits for the running one.
  Future<void> sync() => _syncing ??= _rounds();

  Future<void> _rounds() async {
    try {
      await _ensureOpen();
      do {
        _changed = false;
        await _ask('barechat_hub_sync');
      } while (_changed);
    } finally {
      _syncing = null;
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

  // START_HUB_CORE_STATUS
  /// purpose: the core's sync state, the one record of what the hub is joined
  ///   to, what it has not sent and why the link does not work.
  /// intent: `verdict.kind` (`revoked`, `refused`, `offline`) is the core's own
  ///   finding; the words of an error are never read for it.
  /// intent: the core always says `joined`; an answer without it is not joined.
  Future<HubSyncState> status() async {
    await _ensureOpen();
    final s = await _ask('barechat_hub_status');
    final map = s is Map ? s : const {};
    final verdict = map['verdict'] is Map ? map['verdict'] as Map : const {};
    final kind = verdict['kind'];
    final plugin = map['plugin'] is Map ? map['plugin'] as Map : const {};
    // a verdict without a kind that turned the changes down is a refusal
    final refused =
        kind == 'refused' || (kind == null && verdict['ok'] == false);
    return HubSyncState(
      kind == 'offline' ? 'offline' : '${map['state'] ?? 'offline'}',
      done: (map['done'] as num?)?.toInt(),
      total: (map['total'] as num?)?.toInt(),
      joined: map['joined'] == true,
      unsent: _unsent(map['unsent']),
      revoked: kind == 'revoked',
      plugin: '${plugin['from'] ?? ''} ${plugin['version'] ?? ''}',
      refusal: refused
          ? '${verdict['reason'] ?? verdict['node'] ?? ''}'
          : null,
    );
  }

  // END_HUB_CORE_STATUS
}
