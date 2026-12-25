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
///   made over it; the next call tries again. Only the user, told that the old
///   content will not open, puts such a database aside
///   ([DeviceRecords.startOver]).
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

  /// The secure storage answered and the database does not open with what it
  /// gave: waiting will not help. Not so while the storage gives no answer.
  bool get keyLost => reason == 'no_key' || reason == 'wrong_key';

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

  /// Where the key of the records is lost: keep what is there beside, unread,
  /// and go on with empty records. Does nothing in any other state.
  Future<void> startOver();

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
    Future<String?> Function(String directory)? storeKey,
  }) : _storeKey = storeKey,
       _directory = directory ?? _appDirectory,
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

  /// Set for the records inside an existing store (AccountRecords): its key,
  /// null for an unencrypted one, thrown when it cannot be had. No key is made
  /// then, nothing is started over, and no file means no records.
  final Future<String?> Function(String directory)? _storeKey;

  static Future<String> _appDirectory() async =>
      '${(await AppDirs.support()).path}/device_store';

  final _calls = Serial();

  @override
  Future<Map<String, String>> list(String kind) async {
    if (_storeKey != null &&
        !File('${await _directory()}/$fileName').existsSync()) {
      return {};
    }
    final rows = (await _calls.run(
      () => _call([
        ['list', kind],
      ]),
    )).single as List;
    return {for (final r in rows.cast<List>()) r[0] as String: r[1] as String};
  }

  @override
  Future<void> apply(List<List<String>> ops) async {
    if (ops.isNotEmpty) await _calls.run(() => _call(ops));
  }

  // START_RECORDS_START_OVER
  /// purpose: see [DeviceRecords.startOver].
  /// intent: asked again at the moment of the act, so a storage that answers by
  ///   now, or does not answer at all, keeps the database where it is. The whole
  ///   directory is renamed: the database and its journal files stay together,
  ///   and a stop leaves either the old place or the new one.
  /// sideEffects: renames the directory to `<dir>.aside-<milliseconds>`; the new
  ///   database is made with a key from the secure storage.
  @override
  Future<void> startOver() => _calls.run(() async {
    if (_storeKey != null) return;
    try {
      await _call(const []);
      return;
    } on RecordsUnavailableException catch (e) {
      if (!e.keyLost) rethrow;
    }
    final dir = await _directory();
    await Directory(dir).rename(
      '$dir.aside-${DateTime.now().millisecondsSinceEpoch}',
    );
    _key = null;
    await _call(const []);
  });
  // END_RECORDS_START_OVER

  /// What the core is handed. `stored` is false when the secure storage gave no
  /// answer: what the core then refuses is not a lost key.
  Future<({String key, bool stored, bool plain})> _ask(
    String dir, {
    required bool make,
  }) async {
    final ofStore = _storeKey;
    if (ofStore != null) {
      final key = await ofStore(dir);
      return (key: key ?? '', stored: true, plain: key == null);
    }
    try {
      if (!make) {
        final key = await _keys.existing(dir, budget: keyBudget) ?? '';
        return (key: key, stored: true, plain: false);
      }
      final key = await _keys.obtain(dir, budget: keyBudget);
      return (key: key, stored: true, plain: false);
    } on StoreKeyUnavailableException catch (e) {
      if (_noKeyring() && !e.timedOut) {
        return (key: '', stored: false, plain: true);
      }
      rethrow;
    }
  }

  Future<Object?> _send(
    String dir,
    ({String key, bool stored, bool plain}) with_,
    List<List<String>> ops,
  ) async => jsonDecode(
    await _invoke('barechat_local_store', [
      dir,
      jsonEncode({'key': with_.key, 'plain': with_.plain, 'ops': ops}),
    ]),
  );

  Future<List<Object?>> _call(List<List<String>> ops) async {
    try {
      final dir = await _directory();
      final cached = _key;
      var given = cached != null
          ? (key: cached, stored: true, plain: false)
          : await _ask(dir, make: !await File('$dir/$fileName').exists());
      var answer = await _send(dir, given, ops);
      // A file with nothing in it yet: a new database, which gets a key.
      if (answer is Map && answer['error'] == 'new') {
        given = await _ask(dir, make: true);
        answer = await _send(dir, given, ops);
      }
      final ok = answer is Map ? answer['ok'] : null;
      if (ok is! List) {
        final word = answer is Map ? answer['error'] : null;
        throw RecordsUnavailableException(
          word != 'no_key' && word != 'wrong_key'
              ? 'core'
              : given.stored
              ? '$word'
              : 'storage',
        );
      }
      // Without a key there is nothing to remember: the storage may answer next
      // time.
      if (given.stored && given.key.isNotEmpty) _key = given.key;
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
