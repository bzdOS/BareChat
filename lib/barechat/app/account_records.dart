// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_MODULE_ACCOUNT_RECORDS
/// purpose: what the user wrote under one account and has not sent (scheduled
///   messages, replies not sent), in the record store beside the SDK store of
///   that account, under the same key. It opens without the SDK store.
/// deps: DeviceRecords, `barechat_store_state` of the core, StoreKeyService.
/// invariant: no key and no store is ever made here: without the key of the
///   account nothing is read or written. Signing out removes it with the store.
/// END_MODULE_ACCOUNT_RECORDS
library;

import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/account_record.dart';
import 'package:barechat/barechat/app/account_store_path.dart';
import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract final class AccountRecords {
  static const scheduledKind = 'scheduled';
  static const unsentKind = 'unsent_reply';

  /// Replaced by tests, as is [documents].
  static DeviceRecords Function(String path) make = core;
  static Future<String> Function() documents = _documents;

  static final _opened = <String, DeviceRecords>{};

  static Future<String> _documents() async => (await AppDirs.documents()).path;

  /// The records of the store at [path] in the core, what [make] is.
  static DeviceRecords core(String path) =>
      CoreDeviceRecords(directory: () async => path, storeKey: _storeKey);

  /// The key of the store at [path]: null for an unencrypted one.
  static Future<String?> _storeKey(String path) async {
    final state =
        jsonDecode(await RustSdkBackend.hubCall('barechat_store_state', [path]))
            as Map<String, dynamic>;
    if (state['exists'] != true) {
      throw const RecordsUnavailableException('no_store');
    }
    if (state['encrypted'] != true) return null;
    final key = await StoreKeyService().existing(path, budget: kStoreKeyBudget);
    if (key == null) throw const RecordsUnavailableException('no_key');
    return key;
  }

  /// The records in the store directory [path].
  static DeviceRecords at(String path) => _opened[path] ??= make(path);

  /// The records of [userId]; null when this device has no such account.
  static Future<DeviceRecords?> of(String userId) async {
    final path = await notificationDbPath(await documents(), userId);
    return path == null ? null : at(path);
  }

  /// The store directory of every account on this device, each with its
  /// account. Before any is recorded there is the one store the app opens;
  /// its account is [open], or '' while that is not known.
  static Future<Map<String, String>> stores(String? open) async {
    final prefs = await SharedPreferences.getInstance();
    final lines = prefs.getStringList(kAccountRecordsPrefKey) ?? const [];
    final dir = await documents();
    if (lines.isEmpty) {
      return {await resolveBackgroundDbPath(dir): open ?? ''};
    }
    final out = <String, String>{};
    for (final account in {
      for (final line in lines) line.split(kAccountRecordSeparator).first,
      ?open,
    }) {
      final path = await notificationDbPath(dir, account);
      if (path != null) out[path] = account;
    }
    return out;
  }

  /// The account moved to another store: what waits to be sent goes with it.
  /// False when it could not, and the old store must then be kept.
  static Future<bool> carry(String from, String to) async {
    try {
      final old = at(from);
      final ops = [
        for (final kind in [scheduledKind, unsentKind])
          for (final row in (await old.list(kind)).entries)
            RecordOp.put(kind, row.key, row.value),
      ];
      await at(to).apply(ops);
      return true;
    } catch (e) {
      debugPrint('BareChat: account records not carried (${e.runtimeType})');
      return false;
    }
  }

  /// The account left this device: its records go.
  static Future<void> erase(String path) async {
    _opened.remove(path);
    for (final suffix in ['', '-journal', '-wal', '-shm']) {
      try {
        final file = File('$path/${CoreDeviceRecords.fileName}$suffix');
        if (file.existsSync()) file.deleteSync();
      } catch (e) {
        debugPrint('BareChat: account records not removed (${e.runtimeType})');
      }
    }
  }

  @visibleForTesting
  static void reset() => _opened.clear();
}
