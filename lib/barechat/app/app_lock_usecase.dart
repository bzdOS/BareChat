// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_APP_LOCK_USECASE
/// purpose: PIN storage + biometric availability/authentication for app lock
///   (REQ-MISC-002 biometric_app_unlock_req, REQ-PLAT-017
///   manages_password_and_pin_credentials_req, REQ-PLAT-018
///   mobile_biometric_app_lock_req).
/// intent: The PIN never touches SharedPreferences or any hand-rolled
///   cipher — it lives only in the platform's secure storage (Android
///   Keystore / iOS & macOS Keychain via flutter_secure_storage). Biometric
///   checks go through local_auth, the standard Flutter wrapper around
///   BiometricPrompt (Android) / LAContext (iOS/macOS).
/// END_APP_LOCK_USECASE
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/secure_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

/// Secure PIN storage for app lock. The PIN is written as-is to platform
/// secure storage — never persisted to SharedPreferences, never encrypted
/// with a home-grown cipher (flutter_secure_storage already wraps Keystore /
/// Keychain correctly).
class AppLockUseCase {
  static const _pinKey = 'barechat_app_lock_pin';
  static const _failuresKey = 'barechat_app_lock_failures';
  static const _untilKey = 'barechat_app_lock_until';

  /// Wrong entries that cost nothing; each one after them starts a pause.
  static const freeAttempts = 4;
  static const firstPause = Duration(seconds: 30);
  static const longestPause = Duration(hours: 1);

  final FlutterSecureStorage _storage;
  final DateTime Function() _now;

  AppLockUseCase({FlutterSecureStorage? storage, DateTime Function()? now})
    : _storage = storage ?? openSecureStorage(),
      _now = now ?? DateTime.now;

  /// The pause that follows the [failures]th wrong entry: none for the first
  /// [freeAttempts], then doubling up to [longestPause].
  static Duration pauseAfter(int failures) {
    var over = failures - freeAttempts;
    if (over <= 0) return Duration.zero;
    var pause = firstPause;
    while (--over > 0 && pause < longestPause) {
      pause *= 2;
    }
    return pause < longestPause ? pause : longestPause;
  }

  Future<int> _failures() async =>
      int.tryParse(await _storage.read(key: _failuresKey) ?? '') ?? 0;

  /// How long no PIN is checked yet. It outlives a restart; a clock set back
  /// does not stretch it past the pause that was started.
  Future<Duration> retryAfter() async {
    final until = int.tryParse(await _storage.read(key: _untilKey) ?? '');
    if (until == null) return Duration.zero;
    final left = Duration(
      milliseconds: until - _now().millisecondsSinceEpoch,
    );
    if (left <= Duration.zero) return Duration.zero;
    final pause = pauseAfter(await _failures());
    return left < pause ? left : pause;
  }

  /// Forgets the wrong entries and the pause they started.
  Future<void> resetAttempts() async {
    await _storage.delete(key: _failuresKey);
    await _storage.delete(key: _untilKey);
  }

  Future<bool> hasPin() async => (await _storage.read(key: _pinKey)) != null;

  /// Accepts any non-empty digit string, including leading/trailing zeros
  /// (FC #2388) — no parsing to int happens anywhere in this flow.
  Future<void> setPin(String pin) async {
    await _storage.write(key: _pinKey, value: pin);
    await resetAttempts();
  }

  /// False without looking at [pin] while a pause runs, see [retryAfter].
  Future<bool> verifyPin(String pin) async {
    if (await retryAfter() > Duration.zero) return false;
    final stored = await _storage.read(key: _pinKey);
    if (stored == null) return false;
    if (stored == pin) {
      await resetAttempts();
      return true;
    }
    final failures = await _failures() + 1;
    await _storage.write(key: _failuresKey, value: '$failures');
    final pause = pauseAfter(failures);
    if (pause > Duration.zero) {
      await _storage.write(
        key: _untilKey,
        value: '${_now().add(pause).millisecondsSinceEpoch}',
      );
    }
    return false;
  }

  Future<void> clearPin() async {
    await _storage.delete(key: _pinKey);
    await resetAttempts();
  }
}

/// Biometric availability + authentication (fingerprint/face), offered as an
/// alternative unlock method alongside the PIN (REQ-PLAT-018).
/// purpose: Turns the lock on and takes down the message notifications of
/// [roomIds]: those shown before it still say what was written.
/// output: whether the switch was kept.
Future<bool> turnAppLockOn(
  Iterable<String> roomIds,
  void Function(String roomId) dismiss,
) async {
  final kept = await AppState().setAppLockEnabled(true);
  if (kept) roomIds.toList().forEach(dismiss);
  return kept;
}

class BiometricUseCase {
  final LocalAuthentication _auth;

  BiometricUseCase({LocalAuthentication? auth})
    : _auth = auth ?? LocalAuthentication();

  /// Whether this device can actually prompt for biometrics right now.
  Future<bool> isAvailable() async {
    try {
      final supported = await _auth.isDeviceSupported();
      if (!supported) return false;
      return await _auth.canCheckBiometrics;
    } catch (_) {
      return false;
    }
  }

  /// Whether the device can ask for its own password, PIN or biometrics.
  Future<bool> canAuthenticateDevice() async {
    try {
      return await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  /// Asks for the device's password or biometrics, the proof of the owner when
  /// there is no account to sign in to. Never throws.
  Future<bool> authenticateDevice({required String reason}) async {
    try {
      return await _auth.authenticate(localizedReason: reason);
    } catch (_) {
      return false;
    }
  }

  /// Shows the platform biometric prompt. Never throws — cancellation,
  /// lockout, or any platform error just returns false so callers fall back
  /// to PIN entry.
  Future<bool> authenticate({String reason = 'Unlock BareChat'}) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: true,
      );
    } catch (_) {
      return false;
    }
  }
}
