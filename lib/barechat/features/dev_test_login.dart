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
/// its login redirect. Android gives a launched app no environment to
/// inherit, so on Android the same file is named by a launch intent extra
/// instead, read natively and handed to this code over a method channel.
///
/// ## What it deliberately does NOT do
///
/// * It holds no credential. The path comes from the environment (desktop)
///   or the launch intent extra (Android); the file is
///   read at run time and never committed, so this code contains no homeserver,
///   no account name and no password — those live in the operator's file.
/// * It is inert unless a path was named: a normal launch sets no
///   environment variable and carries no extra, so nothing is read and
///   the app cannot be redirected to a hostile homeserver by accident.
///   On Android the whole branch additionally exists only in debuggable
///   builds — in a release build it is compile-time dead code.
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
import 'package:barechat/barechat/diag_trace.dart';
import 'package:barechat/barechat/features/dev_diagnostics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Environment variable naming the JSON file to log in from.
const String kTestLoginEnvVar = 'BARECHAT_TEST_LOGIN';

/// Android method channel naming the JSON file to log in from. A
/// launched Android app inherits no environment, so
/// [kTestLoginEnvVar] cannot reach one: the activity reads the
/// launch intent extra named [kTestLoginExtraName] and answers it
/// here.
const MethodChannel _testLoginChannel = MethodChannel('im.barechat/test_login');

/// The launch intent extra naming the JSON file to log in from on
/// Android — the platform's replacement for [kTestLoginEnvVar].
const String kTestLoginExtraName = 'im.barechat.TEST_LOGIN';

/// Whether this launch is the Android one, whose path comes from
/// the intent extra rather than the environment. A seam for tests:
/// a `flutter test` runs on the host VM, where [Platform.isAndroid]
/// is always false, so the Android branch can only be exercised
/// through this override. Production code never touches it.
@visibleForTesting
bool Function() testLoginOnAndroid = () => Platform.isAndroid;

/// The environment [kTestLoginEnvVar] is read from, a seam for
/// tests: [Platform.environment] is unmodifiable on the test VM,
/// so a test cannot plant the variable and substitutes the map
/// instead. Production code never touches it.
@visibleForTesting
Map<String, String> Function() testLoginEnvironment = () =>
    Platform.environment;

/// The JSON file's path for this launch: [kTestLoginEnvVar] on the
/// desktop (unchanged), the launch intent extra on Android. Null
/// when this launch named no file — the caller's cue to do nothing.
Future<String?> _testLoginPath() async {
  if (!testLoginOnAndroid()) {
    return testLoginEnvironment()[kTestLoginEnvVar];
  }
  // Debuggable builds only: in a release build this whole branch is
  // compile-time dead code, so no release binary ever asks for the
  // extra — the hook's entire surface is the debug build an operator
  // launches it from.
  if (!kDebugMode) return null;
  try {
    final path = await _testLoginChannel.invokeMethod<String>(
      'getLoginJsonPath',
    );
    return (path == null || path.isEmpty) ? null : path;
  } on PlatformException {
    // No native handler attached (a plain `flutter run`, a test
    // harness): the same as a launch that carried no extra — the
    // hook stays dead.
    return null;
  }
}

/// Reads [kTestLoginEnvVar] (or, on Android, the launch intent
/// extra) and, if it names a usable file, signs in.
///
/// Returns `true` when a login was attempted and succeeded. Called from `main`
/// after [AppState] has initialised the backend and [AccountManager] has
/// loaded, because both are prerequisites of a login — `login()` on a backend
/// that has not been `init()`ed has no session store to write into.
Future<bool> runTestLoginIfRequested() async {
  final path = await _testLoginPath();
  diagTrace('TL path=${path == null ? 'null' : 'set'}');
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
      await diagTraced('TL beginAdd', () => AccountManager().beginAddAccount());
    }
    await diagTraced('TL login', () => BareChatBackend().login(homeserver, user, password));
    final userId = BareChatBackend().userId;
    if (userId == null) {
      bcDebug('testlogin', {'event': 'noUserId'});
      return false;
    }
    // Without this the session lives in the store but no account records it, so
    // it is gone again after a restart.
    await diagTraced('TL addAccount',
        () => AccountManager().addAccount(userId: userId, homeserver: homeserver));
    await diagTraced('TL startSync', () => BareChatBackend().startSync(fromLogin: true));
    diagTrace('TL signedIn');
    bcDebug('testlogin', {'event': 'signedIn', 'userId': userId});
    return true;
  } catch (e) {
    diagTrace('TL loginFailed');
    bcDebug('testlogin', {'event': 'loginFailed', 'error': '$e'});
    return false;
  }
}
