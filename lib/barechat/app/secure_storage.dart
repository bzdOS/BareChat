// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SECURE_STORAGE
/// purpose: One way to open secure storage for secrets (store key, app-lock
/// PIN, agent API keys) that also works on a macOS build with no
/// `keychain-access-groups` entitlement.
// END_SECURE_STORAGE
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// OSStatus errSecMissingEntitlement: the data protection keychain is refused
/// to a macOS app whose signature carries no keychain-access-groups
/// entitlement (an Apple Development build without a provisioning profile, an
/// ad-hoc build). SecItemAdd and SecItemDelete answer with it.
const int errSecMissingEntitlement = -34018;

/// Keychain namespace of this build, from
/// `--dart-define=BARECHAT_KEYCHAIN_NAMESPACE=...`; empty in every shipped
/// build. On Apple systems the keychain is shared by the builds of one user,
/// so a trial build installed beside the app passes its own name and neither
/// reads, replaces nor deletes the app's secrets. The plugin's service name is
/// the only thing it changes; other platforms keep a store per application and
/// ignore it.
const String kKeychainNamespace = String.fromEnvironment(
  'BARECHAT_KEYCHAIN_NAMESPACE',
);

/// purpose: The secure storage every secret goes through.
/// input: [namespace] - the Apple keychain service of this build; empty means the plugin's own.
/// output: a plain [FlutterSecureStorage] on every platform except macOS; on macOS a [KeychainFallbackStorage].
FlutterSecureStorage openSecureStorage({
  String namespace = kKeychainNamespace,
}) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
    return KeychainFallbackStorage(namespace: namespace);
  }
  return _keychain(namespace);
}

/// purpose: One plugin handle for [namespace]; with no namespace the options are the plugin's defaults, untouched.
FlutterSecureStorage _keychain(String namespace) => namespace.isEmpty
    ? const FlutterSecureStorage()
    : FlutterSecureStorage(
        iOptions: IOSOptions(accountName: namespace),
        mOptions: MacOsOptions(accountName: namespace),
      );

/// purpose: The file-based login keychain of macOS for [namespace].
FlutterSecureStorage _fileKeychain(String namespace) => namespace.isEmpty
    ? const FlutterSecureStorage(
        mOptions: MacOsOptions(usesDataProtectionKeychain: false),
      )
    : FlutterSecureStorage(
        mOptions: MacOsOptions(
          accountName: namespace,
          usesDataProtectionKeychain: false,
        ),
      );

/// True when [e] is the plugin's answer for errSecMissingEntitlement.
/// The plugin reports a keychain failure as code "Unexpected security result
/// code" with the OSStatus in details and in the message text.
bool isMissingEntitlement(Object e) =>
    e is PlatformException &&
    (e.details == errSecMissingEntitlement ||
        (e.message ?? '').contains('$errSecMissingEntitlement'));

/// Secure storage for macOS that tries the data protection keychain first and
/// falls back to the file-based login keychain when the first one is refused
/// with errSecMissingEntitlement.
///
/// Why both: the data protection keychain is the right place when the build is
/// signed with a provisioning profile, and a build that already stored secrets
/// there must keep finding them. A build without that entitlement cannot write
/// there at all (every write fails with -34018), so a secret saved from the UI
/// was lost without a trace; the file keychain accepts the same write for a
/// sandboxed app.
///
/// Reads look in the data protection keychain, then in the file keychain, so a
/// secret written by either is found. Writes go to the data protection
/// keychain and only a refusal for the entitlement moves the write to the file
/// keychain; any other error still reaches the caller. Deletes clear both.
/// Per-call platform options are not used by this app and are not forwarded.
class KeychainFallbackStorage extends FlutterSecureStorage {
  /// [primary] and [fallback] are the two keychains; tests pass fakes.
  KeychainFallbackStorage({
    FlutterSecureStorage? primary,
    FlutterSecureStorage? fallback,
    String namespace = kKeychainNamespace,
  }) : _primary = primary ?? _keychain(namespace),
       _fallback = fallback ?? _fileKeychain(namespace),
       super();

  final FlutterSecureStorage _primary;
  final FlutterSecureStorage _fallback;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      await delete(key: key);
      return;
    }
    try {
      await _primary.write(key: key, value: value);
    } catch (e) {
      if (!isMissingEntitlement(e)) rethrow;
      await _fallback.write(key: key, value: value);
    }
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    String? v;
    try {
      v = await _primary.read(key: key);
    } catch (e) {
      if (!isMissingEntitlement(e)) rethrow;
    }
    return v ?? await _fallback.read(key: key);
  }

  @override
  Future<bool> containsKey({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => (await read(key: key)) != null;

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    try {
      await _primary.delete(key: key);
    } catch (e) {
      if (!isMissingEntitlement(e)) rethrow;
    }
    await _fromFile(
      () => _fallback.delete(key: key),
      () async => await _fallback.read(key: key) == null,
    );
  }

  /// Runs a delete in the file keychain. The plugin asks for the synchronizable
  /// item too, and an unentitled build gets -34018 for that question when there
  /// was nothing else to delete: the same answer as "not found". It is an error
  /// only if [gone] says that something is still there.
  Future<void> _fromFile(
    Future<void> Function() delete,
    Future<bool> Function() gone,
  ) async {
    try {
      await delete();
    } catch (e) {
      if (!isMissingEntitlement(e) || !await gone()) rethrow;
    }
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final all = <String, String>{...await _fallback.readAll()};
    try {
      all.addAll(await _primary.readAll());
    } catch (e) {
      if (!isMissingEntitlement(e)) rethrow;
    }
    return all;
  }

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    try {
      await _primary.deleteAll();
    } catch (e) {
      if (!isMissingEntitlement(e)) rethrow;
    }
    await _fromFile(
      _fallback.deleteAll,
      () async => (await _fallback.readAll()).isEmpty,
    );
  }
}
