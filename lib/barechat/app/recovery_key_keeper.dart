// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_RECOVERY_KEY_KEEPER
/// purpose: Hold a newly created recovery key until the user says it is saved.
/// context: The key is handed out once, by the call that creates it. Between
///   that moment and the user's confirmation it lies here, so closing a notice
///   or the app does not lose the only copy.
/// intent: The platform secure storage only, one entry per store directory
///   (per account). The entry being there means "not saved yet"; it is removed
///   on confirmation, sign-out and data reset. A platform with no secure
///   storage keeps nothing: the caller shows the key at once. The key is never
///   written to a file and never logged.
// END_RECOVERY_KEY_KEEPER
library;

import 'dart:async';

import 'package:barechat/barechat/app/secure_storage.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class RecoveryKeyKeeper {
  RecoveryKeyKeeper({FlutterSecureStorage? storage})
    : _storage = storage ?? openSecureStorage();

  final FlutterSecureStorage _storage;

  static String _name(String dbPath) =>
      'recovery_key_${StoreKeyService.storeId(dbPath)}';

  /// Keeps [key] for [dbPath], replacing an older one. False when the secure
  /// storage did not take it within [kStoreKeyBudget] (the caller then has to
  /// show the key); an older key is then dropped, as it no longer
  /// opens anything.
  Future<bool> keep(String dbPath, String key) async {
    try {
      await _storage
          .write(key: _name(dbPath), value: key)
          .timeout(kStoreKeyBudget);
      return true;
    } catch (e) {
      debugPrint('recovery-key: not kept (${e.runtimeType})');
      unawaited(forget(dbPath));
      return false;
    }
  }

  /// The key of [dbPath] the user has not confirmed yet, or null.
  Future<String?> unsaved(String dbPath) async {
    try {
      final key = await _storage.read(key: _name(dbPath));
      return (key == null || key.isEmpty) ? null : key;
    } catch (e) {
      debugPrint('recovery-key: not readable (${e.runtimeType})');
      return null;
    }
  }

  /// Removes the key of [dbPath]. False when the secure storage refused.
  Future<bool> forget(String dbPath) async {
    try {
      await _storage.delete(key: _name(dbPath));
      return true;
    } catch (e) {
      debugPrint('recovery-key: not removed (${e.runtimeType})');
      return false;
    }
  }
}
