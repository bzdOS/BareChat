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
import 'package:flutter/services.dart' show PlatformException;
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

// START_STORE_KEY_CAUSE_TEXT
// purpose: short, single-line, human-readable reason a store key was unavailable, for the start-up screen and bug reports.
// intent: name the real platform error (timeout vs. PlatformException) without key material; the cause is a platform error, StoreKeyService never puts a key into an exception.
// input: the exception. output: at most 300 chars, whitespace collapsed. sideEffects: none.
String storeKeyCauseText(StoreKeyUnavailableException e) {
  final cause = e.cause;
  String text;
  if (e.timedOut) {
    final d = cause is TimeoutException ? cause.duration : null;
    text = d == null ? 'timed out' : 'timed out after ${d.inSeconds}s';
  } else if (cause is PlatformException) {
    text = 'PlatformException: ${[cause.code, if (cause.message != null) cause.message].join(': ')}';
  } else {
    text = '${cause.runtimeType}: $cause';
  }
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return text.length > 300 ? text.substring(0, 300) : text;
}
// END_STORE_KEY_CAUSE_TEXT

/// purpose: Error screen for any exception thrown during start-up. A store-key
/// failure gets its specific message; a timeout and every other exception get
/// the generic screen, so the splash never stays up forever.
Widget startupErrorFor(
  Object error,
  VoidCallback onRetry, {
  Future<void> Function()? onReset,
  Future<bool> Function()? hubUnsent,
}) {
  if (error is StoreKeyUnavailableException) {
    return StartupErrorApp(
      onRetry: onRetry,
      onReset: onReset,
      hubUnsent: hubUnsent,
      storeKeyUnavailable: true,
      storeKeyCause: storeKeyCauseText(error),
    );
  }
  return StartupErrorApp(
    onRetry: onRetry,
    onReset: onReset,
    hubUnsent: hubUnsent,
    error: error.toString(),
  );
}

/// purpose: a store left opening beside the first screen ([ready]) that fails
/// ends on the start-up error screen: [steps] builds it, [show] puts it up.
Future<void> showStoreFailure(
  Future<void> ready,
  Future<Widget?> Function(List<Future<void> Function()> steps) steps,
  void Function(Widget screen) show,
) async {
  final failed = await steps([
    () => startupStep(() => ready, timeout: appInitStepTimeout),
  ]);
  if (failed != null) show(failed);
}

/// purpose: Run start-up [steps] in order; on any exception return the error
/// screen to show, otherwise null.
Future<Widget?> runStartupSteps(
  List<Future<void> Function()> steps,
  VoidCallback onRetry, {
  Future<void> Function()? onReset,
  Future<bool> Function()? hubUnsent,
}) async {
  try {
    for (final step in steps) {
      await step();
    }
  } catch (e) {
    restoreLog(restoreStartupStepFailedLine(e));
    return startupErrorFor(e, onRetry, onReset: onReset, hubUnsent: hubUnsent);
  }
  return null;
}
