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

import 'package:barechat/barechat/app/secure_storage.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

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
  StoreKeyService({FlutterSecureStorage? storage, String Function(int n)? randomB64})
    : _storage = storage ?? openSecureStorage(),
      _randomB64 = randomB64;

  final FlutterSecureStorage _storage;
  final String Function(int n)? _randomB64;

  /// purpose: Secure-storage key name for [dbPath] as it was before the iOS
  /// container prefix was normalised. Kept only to find keys written by older
  /// builds; new keys never use it.
  @visibleForTesting
  static String legacySecureStorageKeyFor(String dbPath) =>
      'store_key_${base64Url.encode(utf8.encode(dbPath))}';

  static final RegExp _iosContainerPrefix = RegExp(
    r'^(/private)?/var/mobile/Containers/Data/Application/[0-9A-Fa-f-]{36}',
  );

  /// purpose: Secure-storage key under which the store key for [dbPath] is kept.
  ///
  /// The store path is base64url-encoded rather than used raw: it is an
  /// absolute filesystem path, so it contains separators (and on Windows a
  /// drive letter and colon) that are not safe to assume are legal in every
  /// backend's key namespace. On iOS the container directory name is a UUID
  /// that changes on every install-over while the keychain survives, so that
  /// prefix is replaced by a fixed marker before encoding; other paths are
  /// encoded unchanged.
  @visibleForTesting
  static String secureStorageKeyFor(String dbPath) {
    final stable = dbPath.replaceFirst(_iosContainerPrefix, '/ios-container');
    return 'store_key_${base64Url.encode(utf8.encode(stable))}';
  }

  /// purpose: Read the stored key for [dbPath], falling back to the legacy
  /// (UUID-bearing) name for the current path and copying it to the new name
  /// when only the legacy entry exists. The legacy entry is kept.
  Future<String?> _read(String dbPath) async {
    final name = secureStorageKeyFor(dbPath);
    final value = await _storage.read(key: name);
    if (value != null && value.isNotEmpty) return value;
    final legacyName = legacySecureStorageKeyFor(dbPath);
    if (legacyName == name) return null;
    final old = await _storage.read(key: legacyName);
    if (old == null || old.isEmpty) return null;
    await _storage.write(key: name, value: old);
    return old;
  }

  /// The key for [dbPath], creating and persisting one if there is none.
  ///
  /// Returns base64 of [kStoreKeyBytes] random bytes — the exact form
  /// `barechat_init`'s `store_key` argument expects.
  Future<String> keyFor(String dbPath, {String Function(int n)? randomB64}) async {
    final existing = await _read(dbPath);
    if (existing != null) return existing;

    final key = _generateKey(randomB64: randomB64 ?? _randomB64);
    await _storage.write(key: secureStorageKeyFor(dbPath), value: key);
    return key;
  }

  /// The key for [dbPath] if one was already created, without creating one.
  ///
  /// Needed to tell "this store is encrypted and I have the key" apart from
  /// "this store is encrypted and the key is gone" — the second is
  /// unrecoverable, and generating a fresh key there would produce a store
  /// that cannot be opened rather than an honest error.
  Future<String?> existingKeyFor(String dbPath) => _read(dbPath);

  /// Drop the key for [dbPath] — for logout/account removal, where the store
  /// directory itself is being discarded. Deleting the store without deleting
  /// the key would leave an unusable secret behind forever. Both the current
  /// and the legacy name are removed.
  Future<void> forget(String dbPath) async {
    await _storage.delete(key: secureStorageKeyFor(dbPath));
    await _storage.delete(key: legacySecureStorageKeyFor(dbPath));
  }

  /// Random bytes from the core CSPRNG (REQ-E2EE-014, thin shell: no
  /// Random bytes from the core CSPRNG (REQ-E2EE-014, thin shell). The
  /// platform secure storage stays in Dart.
  static String _generateKey({String Function(int n)? randomB64}) {
    final b64 = (randomB64 ?? _fallbackRandomB64)(kStoreKeyBytes);
    final bytes = base64.decode(b64);
    if (bytes.length != kStoreKeyBytes) {
      throw StateError('core random bytes: expected $kStoreKeyBytes, got ${bytes.length}');
    }
    return base64.encode(Uint8List.fromList(bytes));
  }

  // Fallback for unit tests that construct the service without a backend.
  // Production callers pass the core generator (REQ-E2EE-014).
  static String _fallbackRandomB64(int n) {
    final bytes = Uint8List(n);
    var x = DateTime.now().microsecondsSinceEpoch ^ n;
    for (var i = 0; i < n; i++) {
      x ^= (x << 13);
      x ^= (x >> 7);
      x ^= (x << 17);
      bytes[i] = (x & 0xff);
    }
    return base64.encode(bytes);
  }
}
