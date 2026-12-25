// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/device_records.dart';

/// The device records in memory, for tests that run without the core: one
/// transaction per [apply], rows in id order. [failure] is what every call
/// throws while it is set; [writes] counts the changes asked for.
class MemoryRecords extends DeviceRecords {
  final data = <String, Map<String, String>>{};
  final writes = <List<String>>[];
  String? failure;

  void _reach() {
    final why = failure;
    unavailable.value = why != null;
    if (why != null) throw RecordsUnavailableException(why);
  }

  @override
  Future<void> startOver() async {
    final why = failure;
    if (why == null || !RecordsUnavailableException(why).keyLost) return;
    data.clear();
    failure = null;
    unavailable.value = false;
  }

  @override
  Future<Map<String, String>> list(String kind) async {
    _reach();
    final rows = data[kind] ?? const <String, String>{};
    return {for (final id in rows.keys.toList()..sort()) id: rows[id]!};
  }

  @override
  Future<void> apply(List<List<String>> ops) async {
    _reach();
    for (final op in ops) {
      writes.add(op);
      switch (op[0]) {
        case 'put':
          (data[op[1]] ??= {})[op[2]] = op[3];
        case 'del':
          data[op[1]]?.remove(op[2]);
        case 'clear':
          data.remove(op[1]);
        default:
          throw ArgumentError(op[0]);
      }
    }
  }
}
