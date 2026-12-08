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
import 'package:barechat/barechat/app/secure_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

/// Secure PIN storage for app lock. The PIN is written as-is to platform
/// secure storage — never persisted to SharedPreferences, never encrypted
/// with a home-grown cipher (flutter_secure_storage already wraps Keystore /
/// Keychain correctly).
class AppLockUseCase {
  static const _pinKey = 'barechat_app_lock_pin';

  final FlutterSecureStorage _storage;

  AppLockUseCase({FlutterSecureStorage? storage})
    : _storage = storage ?? openSecureStorage();

  Future<bool> hasPin() async => (await _storage.read(key: _pinKey)) != null;

  /// Accepts any non-empty digit string, including leading/trailing zeros
  /// (FC #2388) — no parsing to int happens anywhere in this flow.
  Future<void> setPin(String pin) => _storage.write(key: _pinKey, value: pin);

  Future<bool> verifyPin(String pin) async {
    final stored = await _storage.read(key: _pinKey);
    return stored != null && stored == pin;
  }

  Future<void> clearPin() => _storage.delete(key: _pinKey);
}

/// Biometric availability + authentication (fingerprint/face), offered as an
/// alternative unlock method alongside the PIN (REQ-PLAT-018).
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
