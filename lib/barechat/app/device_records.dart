// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_MODULE_DEVICE_RECORDS
/// purpose: what the user wrote or did that belongs to the device, not to one
///   account, in the core's encrypted record store: AI conversations and their
///   model choice, reminders, file histories, contact nicknames. Preferences
///   hold settings only (scripts/check_prefs_writes.py).
/// deps: `barechat_local_store` of the core, StoreKeyService.
/// invariant: a completed [DeviceRecords.apply] is on disk. A database whose
///   key is not given is left as it is: nothing is erased and no new one is
///   made over it; the next call tries again.
/// END_MODULE_DEVICE_RECORDS
library;

import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The records cannot be read or written now; [reason] is a word, never data.
class RecordsUnavailableException implements Exception {
  const RecordsUnavailableException(this.reason);
  final String reason;
  @override
  String toString() => 'RecordsUnavailableException($reason)';
}

/// One change of a [DeviceRecords.apply].
abstract final class RecordOp {
  static List<String> put(String kind, String id, String value) => [
    'put',
    kind,
    id,
    value,
  ];
  static List<String> delete(String kind, String id) => ['del', kind, id];
  static List<String> clear(String kind) => ['clear', kind];
}

abstract class DeviceRecords {
  /// Replaced by tests.
  static DeviceRecords instance = CoreDeviceRecords();

  /// Marks a preferences value whose records are written and which is still to
  /// be erased.
  static const _movedKind = 'moved';

  /// Text of a stored value that could not be read, kept as it was.
  static const unreadableKind = 'unreadable';

  /// True while the last call found the records unreachable.
  final ValueNotifier<bool> unavailable = ValueNotifier(false);

  /// The records of one [kind], by id, in id order.
  Future<Map<String, String>> list(String kind);

  /// All of [ops] in one transaction, or none.
  Future<void> apply(List<List<String>> ops);

  final _moving = Serial();

  // START_MOVE_PREFS
  /// purpose: move preference values into records, once: write, read back,
  ///   erase.
  /// input: name - of this move; keys - the preference keys it covers; build -
  ///   the changes that hold their content.
  /// sideEffects: writes records, then removes [keys]. Stopped at any step it
  ///   loses nothing and does not double: before the erase the preferences are
  ///   whole and the changes are repeatable; after the write the marker says
  ///   the records are the newer copy.
  Future<void> movePrefs(
    SharedPreferences prefs,
    String name,
    Iterable<String> keys,
    List<List<String>> Function() build,
  ) => _moving.run(() => _move(prefs, name, keys, build));

  Future<void> _move(
    SharedPreferences prefs,
    String name,
    Iterable<String> keys,
    List<List<String>> Function() build,
  ) async {
    final present = [
      for (final k in keys)
        if (prefs.containsKey(k)) k,
    ];
    if (present.isEmpty) return;
    if (!(await list(_movedKind)).containsKey(name)) {
      final ops = build();
      await apply([...ops, RecordOp.put(_movedKind, name, '1')]);
      final written = <(String, String), String>{
        for (final op in ops)
          if (op[0] == 'put') (op[1], op[2]): op[3],
      };
      final read = <String, Map<String, String>>{};
      for (final entry in written.entries) {
        final (kind, id) = entry.key;
        final rows = read[kind] ??= await list(kind);
        if (rows[id] != entry.value) {
          await apply([RecordOp.delete(_movedKind, name)]);
          throw const RecordsUnavailableException('not_read_back');
        }
      }
    }
    for (final k in present) {
      if (!await prefs.remove(k)) return;
    }
    await apply([RecordOp.delete(_movedKind, name)]);
  }

  // END_MOVE_PREFS
}

class CoreDeviceRecords extends DeviceRecords {
  CoreDeviceRecords({
    Future<String> Function()? directory,
    StoreKeyService? keys,
    bool Function()? noKeyring,
    Future<String> Function(String symbol, List<String> args)? invoke,
    this.keyBudget = kStoreKeyBudget,
  }) : _directory = directory ?? _appDirectory,
       _givenKeys = keys,
       _noKeyring = noKeyring ?? (() => linuxWithoutSessionBus),
       _invoke = invoke ?? RustSdkBackend.hubCall;

  /// The database file the core keeps in its directory.
  static const fileName = 'local.sqlite3';

  final Future<String> Function() _directory;
  final StoreKeyService? _givenKeys;
  late final StoreKeyService _keys = _givenKeys ?? StoreKeyService();
  final bool Function() _noKeyring;
  final Future<String> Function(String, List<String>) _invoke;
  final Duration keyBudget;
  String? _key;

  static Future<String> _appDirectory() async =>
      '${(await AppDirs.support()).path}/device_store';

  @override
  Future<Map<String, String>> list(String kind) async {
    final rows =
        (await _call([
              ['list', kind],
            ])).single
            as List;
    return {for (final r in rows.cast<List>()) r[0] as String: r[1] as String};
  }

  @override
  Future<void> apply(List<List<String>> ops) async {
    if (ops.isNotEmpty) await _call(ops);
  }

  /// The key to hand the core: the stored one for a database that is there
  /// (empty when there is none: the core then opens a plain database and
  /// refuses a sealed one), a new one for a database that is not.
  Future<String> _keyFor(String dir) async {
    final there = await File('$dir/$fileName').exists();
    try {
      if (there) return await _keys.existing(dir, budget: keyBudget) ?? '';
      return await _keys.obtain(dir, budget: keyBudget);
    } on StoreKeyUnavailableException catch (e) {
      if (_noKeyring() && !e.timedOut) return '';
      rethrow;
    }
  }

  Future<List<Object?>> _call(List<List<String>> ops) async {
    try {
      final dir = await _directory();
      final key = _key ?? await _keyFor(dir);
      final answer = jsonDecode(
        await _invoke('barechat_local_store', [
          dir,
          jsonEncode({'key': key, 'ops': ops}),
        ]),
      );
      final ok = answer is Map ? answer['ok'] : null;
      if (ok is! List) {
        final word = answer is Map ? answer['error'] : null;
        throw RecordsUnavailableException(
          word == 'no_key' || word == 'wrong_key' ? '$word' : 'core',
        );
      }
      _key = key;
      unavailable.value = false;
      return ok;
    } catch (e) {
      unavailable.value = true;
      final failure = e is RecordsUnavailableException
          ? e
          : RecordsUnavailableException('${e.runtimeType}');
      debugPrint('BareChat: device records unavailable (${failure.reason})');
      throw failure;
    }
  }
}

/// Runs calls one after another. An idle one holds no future: a completed one
/// kept from another zone would never call back (widget tests).
class Serial {
  Future<void>? _last;

  Future<T> run<T>(Future<T> Function() body) {
    final before = _last;
    final done = before == null ? body() : before.then((_) => body());
    late final Future<void> mark;
    mark = done.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_last, mark)) _last = null;
    });
    _last = mark;
    return done;
  }
}
