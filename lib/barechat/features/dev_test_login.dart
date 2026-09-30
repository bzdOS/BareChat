// SPDX-FileCopyrightText: 2019-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Non-interactive login for automated desktop runs.
///
/// ## Why this exists
///
/// The Windows UX audit has to photograph the screens BEHIND authentication:
/// the chat list, an open chat, the composer, dark theme, the empty states. The
/// login screen is the only one reachable without an account, and typing
/// credentials into three text fields by simulated keystrokes is exactly the
/// kind of automation that fails quietly — the keystrokes land on a toast or a
/// suggestion chip instead of the field, the login never happens, and the
/// resulting screenshot is a login screen again, indistinguishable from a run
/// that simply had nothing to show.
///
/// This removes the typing from the loop: the desktop build is launched with
/// `BARECHAT_TEST_LOGIN` pointing at a JSON file outside the repository, and
/// the app signs in from it during startup, before the router ever evaluates
/// its login redirect.
///
/// ## What it deliberately does NOT do
///
/// * It holds no credential. The path comes from the environment; the file is
///   read at run time and never committed, so this code contains no homeserver,
///   no account name and no password — those live in the operator's file.
/// * It is inert unless the variable is set. A normal launch does not read an
///   environment variable it never defined, and cannot be redirected to a
///   hostile homeserver by accident.
/// * It does not touch the login UI. The flow it performs is the one the UI
///   performs, through the same backend call.
///
/// ## Failure is visible, not silent
///
/// A missing file, malformed JSON, or a rejected login is logged and the app
/// continues to the normal login screen. Silently swallowing the error would
/// produce a screenshot run that looks successful and photographed the login
/// page — the exact confusion this class is meant to remove.
library;

import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/dev_diagnostics.dart';

/// Environment variable naming the JSON file to log in from.
const String kTestLoginEnvVar = 'BARECHAT_TEST_LOGIN';

/// Reads [kTestLoginEnvVar] and, if it names a usable file, signs in.
///
/// Returns `true` when a login was attempted and succeeded. Called from `main`
/// after [AppState] has initialised the backend and [AccountManager] has
/// loaded, because both are prerequisites of a login — `login()` on a backend
/// that has not been `init()`ed has no session store to write into.
Future<bool> runTestLoginIfRequested() async {
  final path = Platform.environment[kTestLoginEnvVar];
  if (path == null || path.isEmpty) return false;

  final file = File(path);
  if (!file.existsSync()) {
    bcDebug('testlogin', {'event': 'missingFile', 'path': path});
    return false;
  }

  String homeserver;
  String user;
  String password;
  try {
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map) throw const FormatException('not a JSON object');
    homeserver = (decoded['homeserver'] ?? '').toString();
    user = (decoded['user'] ?? '').toString();
    password = (decoded['password'] ?? '').toString();
  } catch (e) {
    bcDebug('testlogin', {'event': 'unreadable', 'error': '$e'});
    return false;
  }
  if (homeserver.isEmpty || user.isEmpty || password.isEmpty) {
    bcDebug('testlogin', {'event': 'incomplete', 'path': path});
    return false;
  }

  try {
    // Same sequence the login screen performs: when an account is already
    // registered the store has to be opened for adding rather than replacing,
    // or the second login wipes the first one's sessions.
    if (AccountManager().accounts.isNotEmpty) {
      await AccountManager().beginAddAccount();
    }
    await BareChatBackend().login(homeserver, user, password);
    final userId = BareChatBackend().userId;
    if (userId == null) {
      bcDebug('testlogin', {'event': 'noUserId'});
      return false;
    }
    // Without this the session lives in the store but no account records it, so
    // it is gone again after a restart.
    await AccountManager().addAccount(userId: userId, homeserver: homeserver);
    await BareChatBackend().startSync();
    bcDebug('testlogin', {'event': 'signedIn', 'userId': userId});
    return true;
  } catch (e) {
    bcDebug('testlogin', {'event': 'loginFailed', 'error': '$e'});
    return false;
  }
}
