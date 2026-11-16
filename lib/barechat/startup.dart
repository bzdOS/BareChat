// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

/// Named, injectable timeout for the startup await chain so unit tests can
/// exercise the timeout path with a short duration instead of the real
/// 30-second wait. See the `startupStep` helper below.
const Duration startupTimeout = Duration(seconds: 30);

/// Runs a single startup step with a hard ceiling, replacing a bare
/// `await body()` so an unresponsive homeserver can't pin the splash screen
/// forever. A never-completing `body()` completes the returned future with
/// a [TimeoutException].
Future<T> startupStep<T>(
  Future<T> Function() body, {
  Duration? timeout,
}) async {
  return body().timeout(timeout ?? startupTimeout);
}

// START_APP_INIT_STEP_TIMEOUT
// purpose: ceiling for the AppState init step, which includes the store-key wait.
// intent: must exceed the 60 s store-key budget so the key outcome, not this generic ceiling, decides first.
// input: none. output: Duration. sideEffects: none.
const Duration appInitStepTimeout = Duration(seconds: 90);
// END_APP_INIT_STEP_TIMEOUT
