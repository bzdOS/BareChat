// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:barechat/barechat/domain/sync_core_state.dart';

/// REQ-AUTH-013 (hard logout, no requirement of its own): when the core ends
/// the session, act on what the core says and nothing else. A hard end
/// (`keepAccount` false) runs [endSession] (the same steps as the explicit
/// logout) and shows the sign-in screen. A soft end (`keepAccount` true: the
/// token is dead but the account stays on the device) never wipes anything;
/// it goes to [goToSignInKeepAccount] when given, otherwise it is left alone.
StreamSubscription<BCSessionEnd> routeOnSessionEnd({
  required Stream<BCSessionEnd> signal,
  required Future<void> Function() endSession,
  required void Function() goToSignIn,
  void Function(BCSessionEnd end)? goToSignInKeepAccount,
}) {
  var handling = false;
  return signal.listen((end) async {
    if (handling) return;
    handling = true;
    try {
      if (end.keepAccount) {
        goToSignInKeepAccount?.call(end);
      } else {
        try {
          await endSession();
        } catch (_) {
          // Best-effort: even if cleanup fails the user must reach sign-in.
        }
        goToSignIn();
      }
    } finally {
      // Re-arm: after the user signs in again, a later revoked token must be
      // handled too (the guard only de-duplicates overlapping signals).
      handling = false;
    }
  });
}

/// The hard-end-only form kept for callers that have just a bare signal:
/// every signal is a hard end.
StreamSubscription<void> routeToSignInOnSessionEnd({
  required Stream<void> signal,
  required Future<void> Function() endSession,
  required void Function() goToSignIn,
}) =>
    routeOnSessionEnd(
      signal: signal.map((_) => const BCSessionEnd.hard()),
      endSession: endSession,
      goToSignIn: goToSignIn,
    );
