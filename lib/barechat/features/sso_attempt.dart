// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SSO_ATTEMPT
/// purpose: The one browser sign-in under way: its random mark, carried in the
///   redirect address, its server and when it began. Kept in secure storage,
///   so it is there when the system ended the app while the browser was open.
/// input: [begin] with the server; [take] with the callback link.
/// output: [begin] — the redirect address; [take] — the server of the attempt
///   the link answers, once and within [lifetime]; null for any other link.
/// sideEffects: writes and removes one secure storage entry.
// END_SSO_ATTEMPT
import 'dart:convert';

import 'package:barechat/barechat/app/secure_storage.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart'
    show RustSdkBackend;
import 'package:flutter/foundation.dart';

class SsoAttempt {
  SsoAttempt._();

  static const lifetime = Duration(minutes: 10);
  static const _callback = 'im.barechat://login-callback';
  static const _key = 'im.barechat.sso_attempt';
  static String? _taken;

  /// This run's copy, for a system whose secure storage refuses a write.
  static String? _memory;

  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  /// Starts an attempt on [homeserver], replacing any earlier one.
  static Future<String> begin(String homeserver) async {
    final state = RustSdkBackend.coreRandomBytesBase64(24);
    _memory = jsonEncode({
      'state': state,
      'homeserver': homeserver,
      'began': now().millisecondsSinceEpoch,
    });
    try {
      await openSecureStorage().write(key: _key, value: _memory);
    } catch (e) {
      debugPrint('SsoAttempt: not kept for a restart: $e');
    }
    return Uri.parse(
      _callback,
    ).replace(queryParameters: {'state': state}).toString();
  }

  static Future<Map<String, dynamic>?> _read() async {
    String? stored;
    try {
      stored = await openSecureStorage().read(key: _key);
    } catch (e) {
      debugPrint('SsoAttempt: the kept attempt could not be read: $e');
    }
    stored ??= _memory;
    if (stored == null) return null;
    final attempt = jsonDecode(stored) as Map<String, dynamic>;
    return attempt['state'] == _taken ? null : attempt;
  }

  /// True while an attempt is kept, answered by no one yet.
  static Future<bool> pending() async => await _read() != null;

  static Future<String?> take(Uri callback) async {
    final attempt = await _read();
    // An answer to something else leaves the attempt to be answered.
    if (attempt == null ||
        callback.queryParameters['state'] != attempt['state'] ||
        // No await since the read: one caller gets it.
        _taken == attempt['state']) {
      return null;
    }
    _taken = attempt['state'] as String;
    _memory = null;
    try {
      await openSecureStorage().delete(key: _key);
    } catch (e) {
      debugPrint('SsoAttempt: the kept attempt was not removed: $e');
    }
    final age = now().millisecondsSinceEpoch - (attempt['began'] as int);
    // A time in the future means the clock was moved: no age to judge by.
    return age < 0 || age > lifetime.inMilliseconds
        ? null
        : attempt['homeserver'] as String;
  }

  /// True for an answer this run has already taken: the system may hand the
  /// same link over twice.
  static bool isRepeat(Uri callback) =>
      _taken != null && callback.queryParameters['state'] == _taken;

  /// What a new process has of an earlier one: the storage only.
  @visibleForTesting
  static void debugForgetMemory() {
    _taken = null;
    _memory = null;
  }
}
