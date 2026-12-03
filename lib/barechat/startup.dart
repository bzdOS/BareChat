// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_STARTUP
/// purpose: Start-up step helpers: a per-step timeout and the mapping from any start-up failure to the error screen.
// END_STARTUP

import 'dart:async';

import 'package:barechat/barechat/app/restore_log.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/startup_error_app.dart';
import 'package:flutter/widgets.dart';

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
  final limit = timeout ?? startupTimeout;
  return body().timeout(
    limit,
    onTimeout: () => throw TimeoutException(
      'a start-up step did not finish within ${limit.inSeconds} s '
      '(the data directory or secure storage may be unavailable)',
      limit,
    ),
  );
}

// START_APP_INIT_STEP_TIMEOUT
// purpose: ceiling for the AppState init step, which includes the store-key wait.
// intent: must exceed the 60 s store-key budget so the key outcome, not this generic ceiling, decides first.
// input: none. output: Duration. sideEffects: none.
const Duration appInitStepTimeout = Duration(seconds: 90);
// END_APP_INIT_STEP_TIMEOUT

/// purpose: Error screen for any exception thrown during start-up. A store-key
/// failure gets its specific message; a timeout and every other exception get
/// the generic screen, so the splash never stays up forever.
Widget startupErrorFor(
  Object error,
  VoidCallback onRetry, {
  Future<void> Function()? onReset,
}) {
  if (error is StoreKeyUnavailableException) {
    return StartupErrorApp(onRetry: onRetry, onReset: onReset, storeKeyUnavailable: true);
  }
  return StartupErrorApp(onRetry: onRetry, onReset: onReset, error: error.toString());
}

/// purpose: Run start-up [steps] in order; on any exception return the error
/// screen to show, otherwise null.
Future<Widget?> runStartupSteps(
  List<Future<void> Function()> steps,
  VoidCallback onRetry, {
  Future<void> Function()? onReset,
}) async {
  try {
    for (final step in steps) {
      await step();
    }
  } catch (e) {
    restoreLog(restoreStartupStepFailedLine(e));
    return startupErrorFor(e, onRetry, onReset: onReset);
  }
  return null;
}
