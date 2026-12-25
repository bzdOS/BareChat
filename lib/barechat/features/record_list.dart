// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_MODULE_RECORD_LIST
/// purpose: a capped newest-first history of JSON entries in the device
///   records, moved once from the preference string list of earlier builds.
/// invariant: nothing here throws: a history is a convenience. While the
///   records are unreachable it reads as empty and changes are dropped.
/// END_MODULE_RECORD_LIST
library;

import 'dart:convert';

import 'package:barechat/barechat/app/device_records.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class RecordList {
  RecordList({
    required this.kind,
    required this.prefsKey,
    required this.maxEntries,
    required this.timeKey,
  });

  final String kind;
  final String prefsKey;
  final int maxEntries;

  /// The entry field holding its time in milliseconds.
  final String timeKey;

  final _serial = Serial();
  int _last = 0;

  /// Ids sort by time; entries of one millisecond keep the order they came in.
  static String _id(int order) => order.toString().padLeft(19, '0');

  Map<String, dynamic>? _read(String raw) {
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> _move() async {
    final p = await SharedPreferences.getInstance();
    await DeviceRecords.instance.movePrefs(p, kind, [prefsKey], () {
      // Newest first in the old list.
      final lines = p.getStringList(prefsKey) ?? const [];
      return [
        for (final (i, line) in lines.indexed)
          if (_read(line) case final j?)
            RecordOp.put(
              kind,
              _id(
                ((j[timeKey] as num?)?.toInt() ?? 0) * 1000 + lines.length - i,
              ),
              line,
            )
          else
            RecordOp.put(
              DeviceRecords.unreadableKind,
              '$prefsKey/${lines.length - i}',
              line,
            ),
      ];
    });
  }

  /// Ids and entries, oldest first.
  Future<List<(String, Map<String, dynamic>)>> _rows() async {
    await _move();
    return [
      for (final row in (await DeviceRecords.instance.list(kind)).entries)
        if (_read(row.value) case final j?) (row.key, j),
    ];
  }

  Future<void> _guarded(Future<void> Function() body) async {
    try {
      await _serial.run(body);
    } catch (e) {
      debugPrint('BareChat: $kind history not changed (${e.runtimeType})');
    }
  }

  /// Newest first.
  Future<List<Map<String, dynamic>>> list() async {
    try {
      return await _serial.run(
        () async => [for (final (_, j) in (await _rows()).reversed) j],
      );
    } catch (e) {
      debugPrint('BareChat: $kind history not read (${e.runtimeType})');
      return const [];
    }
  }

  /// Puts [entry] first; [replaces] picks the older entries it stands for.
  Future<void> add(
    Map<String, dynamic> entry, {
    bool Function(Map<String, dynamic>)? replaces,
  }) => _guarded(() async {
    final rows = await _rows();
    final gone = [
      for (final (id, j) in rows)
        if (replaces != null && replaces(j)) id,
    ];
    final kept = [
      for (final (id, _) in rows)
        if (!gone.contains(id)) id,
    ];
    var order = (entry[timeKey] as int) * 1000;
    if (order <= _last) order = _last + 1;
    _last = order;
    final over = kept.length + 1 - maxEntries;
    await DeviceRecords.instance.apply([
      for (final id in gone) RecordOp.delete(kind, id),
      for (final id in kept.take(over > 0 ? over : 0))
        RecordOp.delete(kind, id),
      RecordOp.put(kind, _id(order), jsonEncode(entry)),
    ]);
  });

  Future<void> clear() => _guarded(() async {
    await _move();
    await DeviceRecords.instance.apply([RecordOp.clear(kind)]);
  });

  Future<void> removeWhere(bool Function(Map<String, dynamic>) test) =>
      _guarded(() async {
        final rows = await _rows();
        await DeviceRecords.instance.apply([
          for (final (id, j) in rows)
            if (test(j)) RecordOp.delete(kind, id),
        ]);
      });
}
