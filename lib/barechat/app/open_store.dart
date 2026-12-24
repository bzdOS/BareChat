// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/foundation.dart';

import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/domain/store_key.dart';

/// How opening a stored account behind the app ended.
enum StoredOpen {
  ready,

  /// The store holds no session, or one of another account.
  noSession,

  /// The store is encrypted and secure storage did not give its key.
  noKey,
}

/// The one way to open an account's store outside the app's own backend (a
/// sync behind the open account, a wake from a notification, a pusher of a
/// closed account): the key from secure storage first, then the store. The
/// backend comes back only when [StoredOpen.ready]; the caller disposes it.
Future<(StoredOpen, RustSdkBackend?)> openStoredAccount(
  String dbPath, {
  String? account,
  bool offUi = false,
  RustSdkBackend Function()? make,
  StoreKeyService? keys,
}) async {
  final backend = (make ?? RustSdkBackend.new)();
  (StoredOpen, RustSdkBackend?) no(StoredOpen why, [Object? error]) {
    backend.dispose();
    // The kind of the error only: nothing from secure storage is written out.
    debugPrint(
      'Stored account not opened: ${why.name}'
      '${error == null ? '' : ' (${error.runtimeType})'}',
    );
    return (why, null);
  }

  var key = const StoreKey.unencrypted();
  try {
    if ((await backend.storeState(dbPath)).encrypted) {
      final value = await (keys ?? StoreKeyService()).existing(dbPath);
      if (value == null) return no(StoredOpen.noKey);
      key = StoreKey(value);
    }
  } catch (e) {
    return no(StoredOpen.noKey, e);
  }
  // A core that does not open the store is the caller's error to handle.
  try {
    if (offUi) {
      await backend.initOffUi(dbPath: dbPath, storeKey: key);
    } else {
      await backend.init(dbPath: dbPath, storeKey: key);
    }
  } catch (_) {
    backend.dispose();
    rethrow;
  }
  if (!backend.isLoggedIn || (account != null && backend.userId != account)) {
    return no(StoredOpen.noSession);
  }
  return (StoredOpen.ready, backend);
}
