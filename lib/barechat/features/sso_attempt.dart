// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SSO_ATTEMPT
/// purpose: The one browser sign-in under way in this run of the app: its
///   random mark, carried in the redirect address, and its server.
/// input: [begin] with the server; [take] with the callback link.
/// output: [begin] — the redirect address; [take] — the server of the attempt
///   the link answers, once; null for any other link.
/// sideEffects: memory only; nothing outlives the process.
// END_SSO_ATTEMPT
import 'package:barechat/barechat/backend/rust_sdk_backend.dart'
    show RustSdkBackend;

class SsoAttempt {
  SsoAttempt._();

  static const _callback = 'im.barechat://login-callback';
  static String? _state;
  static String? _homeserver;

  /// Starts an attempt on [homeserver], replacing any earlier one.
  static String begin(String homeserver) {
    _state = RustSdkBackend.coreRandomBytesBase64(24);
    _homeserver = homeserver;
    return Uri.parse(
      _callback,
    ).replace(queryParameters: {'state': _state}).toString();
  }

  static String? take(Uri callback) {
    if (_state == null || callback.queryParameters['state'] != _state) {
      return null;
    }
    final homeserver = _homeserver;
    forget();
    return homeserver;
  }

  static void forget() {
    _state = null;
    _homeserver = null;
  }
}
