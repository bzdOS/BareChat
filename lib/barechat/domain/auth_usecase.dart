// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_AUTH_USECASE
/// purpose: Authentication operations — login, register, logout, session state.
/// Extracted from barechat_backend.dart.
/// END_AUTH_USECASE

import 'package:barechat/barechat/config.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';

/// purpose: Manages user authentication state and operations.
class AuthUseCase {
  final MatrixBackend _backend;
  String? homeserver;

  AuthUseCase(this._backend);

  bool get isLoggedIn => _backend.isLoggedIn;
  String? get userId => _backend.userId;

  Future<void> login(String hs, String user, String password) async {
    homeserver = hs;
    await _backend.login(hs, user, password);
  }

  Future<void> register(
    String hs,
    String user,
    String password, {
    String? displayName,
  }) async {
    homeserver = hs;
    await _backend.register(
      hs,
      user,
      password,
      displayName: displayName ?? BareChatConfig.defaultDeviceName,
    );
  }

  /// REQ-AUTH-025/027/009: retry registration after completing one UIA
  /// stage (registration token, phone/email 3pid, or a fallback
  /// acknowledgement) — see [MatrixBackend.registerWithAuth].
  Future<void> registerWithAuth(
    String hs,
    String user,
    String password,
    Map<String, dynamic> authData,
  ) async {
    homeserver = hs;
    await _backend.registerWithAuth(hs, user, password, authData);
  }

  /// REQ-AUTH-001/009/017/020: finish an SSO/CAS login after the browser
  /// redirected back to the app with a `loginToken`.
  Future<void> loginWithToken(String hs, String loginToken) async {
    homeserver = hs;
    await _backend.loginWithToken(hs, loginToken);
  }

  /// REQ-AUTH-020: log in directly with an already-issued access token.
  Future<void> loginWithAccessToken(
    String hs,
    String userId,
    String deviceId,
    String accessToken,
  ) async {
    homeserver = hs;
    await _backend.loginWithAccessToken(hs, userId, deviceId, accessToken);
  }

  Future<void> logout() async {
    await _backend.logout();
  }

  /// Change the Matrix account password (REQ-PLAT-017 / REQ-AUTH-012).
  /// The homeserver requires the current password as UIA proof — see
  /// native/barechat_core/src/lib.rs:barechat_change_password.
  Future<void> changePassword(String oldPassword, String newPassword) =>
      _backend.changePassword(oldPassword, newPassword);

  /// REQ-AUTH-006: permanently deactivate (delete) the account server-side.
  Future<void> deactivateAccount(String password) =>
      _backend.deactivateAccount(password);

  /// REQ-AUTH-006: probe which UIA stage(s) the homeserver actually
  /// requires to deactivate this account (password vs. an SSO-only
  /// account's `m.login.sso`) — see [MatrixBackend.deactivateAccountUiaInfo].
  Future<DeactivateUiaInfo> deactivateAccountUiaInfo() =>
      _backend.deactivateAccountUiaInfo();

  /// REQ-AUTH-006: complete deactivation with a specific UIA stage — see
  /// [MatrixBackend.deactivateAccountWithAuth].
  Future<void> deactivateAccountWithAuth(Map<String, dynamic> authData) =>
      _backend.deactivateAccountWithAuth(authData);

  /// REQ-AUTH-013: refresh the access token issued at login. A no-op when
  /// the current session has no refresh token — see
  /// native/barechat_core/src/lib.rs:barechat_refresh_access_token.
  Future<void> refreshAccessToken() => _backend.refreshAccessToken();

  /// REQ-ROOM-025: export the currently logged-in session as a
  /// passphrase-encrypted blob — see [MatrixBackend.exportSession].
  Future<String> exportSession(String passphrase, String path) =>
      _backend.exportSession(passphrase, path);

  /// REQ-ROOM-025: decrypt and restore a previously-exported session into
  /// [dbPath] — see [MatrixBackend.importSession]. Returns the restored
  /// account's homeserver URL.
  Future<String> importSession(
    String dbPath,
    String exportJson,
    String passphrase,
  ) => _backend.importSession(dbPath, exportJson, passphrase);
}
