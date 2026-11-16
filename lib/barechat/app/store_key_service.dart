// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_MODULE_STORE_KEY
/// purpose: Own the at-rest encryption key for a local matrix-sdk store.
/// context: The sqlite store and the `session.json` beside it hold message
///   history, room state, the device's crypto identity, and the access token.
///   Until this existed they were written in plaintext, protected only by
///   filesystem permissions — weaker than upstream FluffyChat, which kept an
///   SQLCipher-encrypted database with its key in the platform secure storage.
/// intent: Generate one random 256-bit key per store directory, keep it in the
///   platform secure storage, and hand it to the Rust core on every open.
///
/// What this does and does not buy, stated plainly because it is easy to
/// overstate: the key lives in the platform secure storage, so the threat it
/// actually defends against is someone reading the app's data directory
/// WITHOUT being able to read that storage — a stolen unencrypted disk, a
/// careless backup, another app on a device whose sandbox holds, forensic
/// recovery of deleted files. It does not defend against code running as this
/// user on an unlocked device, because such code can ask the secure storage
/// for the key exactly as this app does. How much that matters varies by
/// platform: Android keys are held by the Keystore (hardware-backed where
/// available), Windows uses DPAPI, and desktop Linux uses the login keyring,
/// which any process running as the user can read once it is unlocked.
/// END_MODULE_STORE_KEY
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Number of random bytes in a store key. Matches `[u8; 32]` on the Rust side
/// (`decode_store_key`), which rejects any other length rather than padding.
const int kStoreKeyBytes = 32;

/// Default budget for obtaining a store key; the first Android keystore use
/// on a fresh install can take most of it.
const Duration kStoreKeyBudget = Duration(seconds: 60);

// START_STORE_KEY_UNAVAILABLE
// purpose: signal that no at-rest key could be obtained, so no store was created.
// intent: lets start-up show a specific message instead of a network error or a plaintext store; it is a TimeoutException so older catch sites still see timeouts.
// input: cause (underlying error, may be null), timedOut.
// output: exception object.
// sideEffects: none.
class StoreKeyUnavailableException implements TimeoutException {
  StoreKeyUnavailableException(this.cause, {required this.timedOut});
  final Object? cause;
  final bool timedOut;
  @override
  Duration? get duration => null;
  @override
  String get message => 'the at-rest store key is unavailable (timedOut: $timedOut)';
  @override
  String toString() => 'StoreKeyUnavailableException(timedOut: $timedOut, cause: ${cause?.runtimeType})';
}
// END_STORE_KEY_UNAVAILABLE

/// Reads and creates the at-rest key for a store directory.
///
/// One key per store path, not one per app: [AccountManager] gives every
/// account its own store directory, and sharing a key across them would mean
/// one compromised key exposes every account.
class StoreKeyService {
  StoreKeyService({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  /// Secure-storage key under which the store key for [dbPath] is kept.
  ///
  /// The store path is base64url-encoded rather than used raw: it is an
  /// absolute filesystem path, so it contains separators (and on Windows a
  /// drive letter and colon) that are not safe to assume are legal in every
  /// backend's key namespace. Encoding is reversible, which matters only for
  /// debugging — nothing reads it back.
  @visibleForTesting
  static String secureStorageKeyFor(String dbPath) =>
      'store_key_${base64Url.encode(utf8.encode(dbPath))}';

  /// The key for [dbPath], creating and persisting one if there is none.
  ///
  /// Returns base64 of [kStoreKeyBytes] random bytes — the exact form
  /// `barechat_init`'s `store_key` argument expects.
  Future<String> keyFor(String dbPath) async {
    final name = secureStorageKeyFor(dbPath);
    final existing = await _storage.read(key: name);
    if (existing != null && existing.isNotEmpty) return existing;

    final key = _generateKey();
    await _storage.write(key: name, value: key);
    return key;
  }

  /// The key for [dbPath] if one was already created, without creating one.
  ///
  /// Needed to tell "this store is encrypted and I have the key" apart from
  /// "this store is encrypted and the key is gone" — the second is
  /// unrecoverable, and generating a fresh key there would produce a store
  /// that cannot be opened rather than an honest error.
  Future<String?> existingKeyFor(String dbPath) async {
    final value = await _storage.read(key: secureStorageKeyFor(dbPath));
    return (value == null || value.isEmpty) ? null : value;
  }

  /// Drop the key for [dbPath] — for logout/account removal, where the store
  /// directory itself is being discarded. Deleting the store without deleting
  /// the key would leave an unusable secret behind forever.
  Future<void> forget(String dbPath) async {
    await _storage.delete(key: secureStorageKeyFor(dbPath));
  }

  /// `Random.secure()` is the platform CSPRNG (`/dev/urandom`,
  /// `BCryptGenRandom`, `SecRandomCopyBytes`), not the seeded `Random()` —
  /// which would make every install's key predictable from its seed.
  static String _generateKey() {
    final rng = Random.secure();
    final bytes = Uint8List(kStoreKeyBytes);
    for (var i = 0; i < kStoreKeyBytes; i++) {
      bytes[i] = rng.nextInt(256);
    }
    return base64.encode(bytes);
  }
}
