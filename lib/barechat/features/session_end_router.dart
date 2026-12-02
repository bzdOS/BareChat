// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

/// REQ-AUTH-013 (hard logout, no requirement of its own): when the server ends the session for good (hard logout:
/// M_UNKNOWN_TOKEN with soft_logout=false), end the local session through the
/// same steps as the explicit logout and show the sign-in screen. A soft
/// logout never reaches [signal] (the core only flags hard ones), so it is
/// not handled here.
StreamSubscription<void> routeToSignInOnSessionEnd({
  required Stream<void> signal,
  required Future<void> Function() endSession,
  required void Function() goToSignIn,
}) {
  var handling = false;
  return signal.listen((_) async {
    if (handling) return;
    handling = true;
    try {
      await endSession();
    } catch (_) {
      // Best-effort: even if cleanup fails the user must reach sign-in.
    }
    goToSignIn();
    // Re-arm: after the user signs in again, a later revoked token must be
    // handled too (the guard only de-duplicates overlapping signals).
    handling = false;
  });
}
