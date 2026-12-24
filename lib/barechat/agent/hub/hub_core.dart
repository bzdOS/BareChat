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
// contract: every core export answers `{"ok": value}` or `{"error": text,
//   "kind": word}`; an error becomes [HubError]. An invitation or the storage
//   key never reaches a log or an error.
// END_AI_HEADER

import 'package:barechat/barechat/app/app_dirs.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;

/// Runs one core export and returns its JSON envelope.
typedef HubInvoke = Future<String> Function(String symbol, List<String> args);

class HubError implements Exception {
  /// The core's own words: for the details and the log, not for the screen.
  final String message;

  /// The core's `kind` field of the failure, when it sent one.
  final String? kind;
  const HubError(this.message, {this.kind});
  @override
  String toString() => message;
}

/// The hub's device key lies in the open although the core was given a key to
/// seal it with.
class HubKeyNotSealed extends HubError {
  const HubKeyNotSealed()
    : super(
        kind: 'local',
        'the hub did not seal the device key; the connection is not usable',
      );
}

/// The secure storage did not give the hub's key. Nothing on disk changed: a
/// connection stays, and the next use asks again.
class HubKeyUnavailable extends HubError {
  const HubKeyUnavailable()
    : super(
        kind: 'key-locked',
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

/// The sync state; while a join loads the hub, how far it is.
class HubSyncState {
  /// `offline`, `synced`, `syncing` or `joining`: a first load that is not
  /// finished and that the core goes on with by itself, also after a restart.
  final String state;

  /// What the running or the last attempt of a load was at: `connect`,
  /// `download` or `unpack`.
  final String? phase;

  /// Bytes taken from the server; how many there are in all is not known.
  final int? received;

  /// Files written and in all while unpacking.
  final int? done;
  final int? total;

  /// Unix seconds of the next attempt of a load; null while one runs.
  final int? retryAt;

  /// Unix seconds of the last exchange that got through; null before one.
  final int? at;

  /// Why the last exchange did not get through or was not taken, in the core's
  /// words; [kind] is the same as a field.
  final String? reason;
  final String? kind;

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
    this.phase,
    this.received,
    this.done,
    this.total,
    this.retryAt,
    this.at,
    this.reason,
    this.kind,
    this.joined = false,
    this.unsent = false,
    this.refusal,
    this.revoked = false,
    this.plugin = '',
  });

  bool get joining => state == 'joining';

  /// The kind of the failure that stands: a key not taken, changes turned
  /// down, or the last exchange or load that did not get through; null while
  /// there is none. Empty when the core named no kind.
  String? get failure {
    if (revoked) return 'revoked';
    if (refusal != null) return 'refused';
    return reason == null ? null : kind ?? '';
  }

  /// A load between two attempts.
  bool get waiting => joining && retryAt != null;

  /// How much of the unpacking is done, from 0 to 1; null outside of it.
  double? get unpacked {
    final d = done, t = total;
    if (d == null || t == null || t <= 0) return null;
    return (d / t).clamp(0, 1).toDouble();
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

  /// The failure of the status already written to the log.
  String? _journalled;

  /// The open hub was given a storage key.
  bool _sealing = false;
  Future<void>? _opening;

  /// The one look at the hub on disk, see [peek].
  Future<void>? _peeked;

  /// Open tasks of the whole hub as last read; null until the rooms were.
  final ValueNotifier<int?> openTasks = ValueNotifier(null);

  /// The sync state as [status] or [peek] last read it; null until one did.
  final ValueNotifier<HubSyncState?> link = ValueNotifier(null);

  /// True while a [sync] of this process runs.
  final ValueNotifier<bool> exchanging = ValueNotifier(false);

  /// The one sync in flight; [_changed] asks it for one more round.
  Future<void>? _syncing;
  bool _changed = false;

  static Future<String> _appHubDirectory() async =>
      '${(await AppDirs.support()).path}/hub';

  // START_HUB_CORE_ASK
  /// purpose: one export, its envelope opened.
  Future<Object?> _ask(String symbol, [List<String> args = const []]) async {
    final Object? envelope;
    try {
      envelope = jsonDecode(await _invoke(symbol, args));
    } catch (e) {
      // A core built without the hub has no such symbol.
      AgentLog.error('HubCore', 'hub_core_call_failed', cause: symbol);
      throw HubError('$symbol: ${e.runtimeType}', kind: 'local');
    }
    if (envelope is Map && envelope.containsKey('ok')) return envelope['ok'];
    final error = envelope is Map ? envelope['error'] : null;
    throw HubError(
      '${error ?? '$symbol: no answer'}',
      kind: envelope is Map ? envelope['kind'] as String? : null,
    );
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
      throw HubError(e.message.replaceAll(key, '…'), kind: e.kind);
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
    if (status is Map) _requireSealed(status);
  }

  /// Only a sealed key passes. No word on the key passes for a repository on
  /// this disk alone, which has none: the core says so in `transport`, the
  /// address is never read for it.
  void _requireSealed(Map<Object?, Object?> status) {
    final storage = status['key_storage'];
    final keyless = storage == null && status['transport'] == 'disk';
    if (_sealing &&
        status['joined'] == true &&
        storage != 'sealed' &&
        !keyless) {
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
    _peeked = null;
    link.value = null;
    openTasks.value = null;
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

  // START_HUB_CORE_PEEK
  /// purpose: what the last exchange left on disk, into [link], so a line can
  ///   tell it right after a start. Asked once; the hub is not opened, and
  ///   neither its key nor the network is asked for.
  /// intent: the answer says nothing of unsent changes; the core reads the disk
  ///   for it off the UI thread, as every call of the core does.
  Future<void> peek() => _peeked ??= _peek();

  Future<void> _peek() async {
    if (link.value != null) return;
    try {
      final s = await _ask('barechat_hub_peek', [await _directory()]);
      // The open hub may have answered meanwhile: its word is newer.
      link.value ??= _stateOf(s is Map ? s : const {});
    } catch (e) {
      AgentLog.error('HubCore', 'hub_peek_failed', cause: e.runtimeType);
    }
  }
  // END_HUB_CORE_PEEK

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
    if (view is! Map<String, dynamic>) {
      throw const HubError('no view', kind: 'local');
    }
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
      journal('hub_sync_failed', e);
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
      final scrubbed = HubError(scrubInvite(e.message, invite), kind: e.kind);
      journal('hub_join_failed', scrubbed);
      throw scrubbed;
    }
    await _checkSealed();
  }

  /// The core's words go to the log, to be sent on; callers cut secrets first.
  static void journal(String event, HubError e) => AgentLog.error(
    'HubCore',
    event,
    fields: {'kind': e.kind, 'text': e.message},
  );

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
      exchanging.value = true;
      do {
        _changed = false;
        await _ask('barechat_hub_sync');
      } while (_changed);
    } finally {
      exchanging.value = false;
      _syncing = null;
    }
  }

  /// [sync] for callers that only need the state to catch up.
  Future<void> trySync() async {
    try {
      await sync();
    } on HubError catch (e) {
      journal('hub_sync_failed', e);
    }
  }
  // END_HUB_CORE_SYNC

  /// The kinds of a repository that was not talked to.
  static const _unreached = {'offline', 'silent', 'address', 'server-key'};

  // START_HUB_CORE_STATUS
  /// purpose: the core's sync state, the one record of what the hub is joined
  ///   to, what it has not sent and why the link does not work.
  /// intent: `verdict.kind` is the core's own finding; the words of an error are
  ///   never read for it.
  /// intent: the core always says `joined`; an answer without it is not joined.
  ///   A load that goes on by itself may join with no [join] call waiting, so
  ///   the device key is checked here too.
  Future<HubSyncState> status() async {
    await _ensureOpen();
    final s = await _ask('barechat_hub_status');
    final map = s is Map ? s : const {};
    _requireSealed(map);
    final next = _stateOf(map);
    final verdict = map['verdict'] is Map ? map['verdict'] as Map : const {};
    final reason = next.reason;
    if (reason != null && reason != _journalled) {
      journal(
        'hub_exchange_failed',
        HubError(reason, kind: verdict['kind'] as String?),
      );
    }
    _journalled = reason;
    return link.value = next;
  }

  /// The core's status object as a state.
  static HubSyncState _stateOf(Map<Object?, Object?> map) {
    final joined = map['joined'] == true;
    final verdict = map['verdict'] is Map ? map['verdict'] as Map : const {};
    final kind = verdict['kind'];
    final plugin = map['plugin'] is Map ? map['plugin'] as Map : const {};
    // a verdict without a kind that turned the changes down is a refusal
    final refused =
        kind == 'refused' || (kind == null && verdict['ok'] == false);
    final state = '${map['state'] ?? 'offline'}';
    final failed = verdict['ok'] == false;
    final reason = failed ? verdict['reason'] as String? : null;
    return HubSyncState(
      // A cut load is still a load: its verdict says only why it waits.
      _unreached.contains(kind) && state != 'joining' ? 'offline' : state,
      phase: map['phase'] as String?,
      received: (map['received'] as num?)?.toInt(),
      done: (map['done'] as num?)?.toInt(),
      total: (map['total'] as num?)?.toInt(),
      retryAt: (map['retry_at'] as num?)?.toInt(),
      at: (map['at'] as num?)?.toInt(),
      reason: reason,
      kind: kind as String?,
      joined: joined,
      unsent: _unsent(map['unsent']),
      revoked: kind == 'revoked',
      plugin: '${plugin['from'] ?? ''} ${plugin['version'] ?? ''}',
      // A load the repository turned down is told by [reason].
      refusal: joined && refused
          ? '${verdict['reason'] ?? verdict['node'] ?? ''}'
          : null,
    );
  }

  // END_HUB_CORE_STATUS
}
