// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: one distinct log line per way the start-up session restore can fail.
/// context: a relaunch that showed the sign-in form left no trace of why.
/// Lines name the reason and the file path only: never a token, password, key
/// or user id value.
library;

import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/diag_trace.dart';
import 'package:flutter/foundation.dart';

/// Where restore lines go; tests replace it to capture them.
@visibleForTesting
void Function(String line) restoreLogSink = _defaultSink;

void _defaultSink(String line) {
  debugPrint(line);
  diagTrace(line);
}

void restoreLog(String line) => restoreLogSink(line);

/// Pure: the failure line for `<dbPath>/session.json`, or null when the file
/// is present, readable and parseable as JSON.
String? sessionFileFailureLine(String dbPath) {
  final path = '$dbPath${Platform.pathSeparator}session.json';
  final f = File(path);
  if (FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound) {
    return 'restore: session.json absent path=$path';
  }
  final String text;
  try {
    text = f.readAsStringSync();
  } catch (e) {
    return 'restore: session.json unreadable path=$path error=${e.runtimeType}';
  }
  try {
    jsonDecode(text);
  } on FormatException {
    return 'restore: session.json unparseable path=$path';
  }
  return null;
}

String restoreStoreKeyAbsentLine(String dbPath) =>
    'restore: store key absent path=$dbPath';

String restoreStoreKeyUnavailableLine(String dbPath, Object cause) =>
    'restore: store key unavailable path=$dbPath error=${cause.runtimeType}';

String restoreStoreOpenFailedLine(String dbPath, Object error) =>
    'restore: store open failed path=$dbPath error=$error';

String restoreClientBuildFailedLine(String dbPath) =>
    'restore: client build failed path=$dbPath (session.json present, core is not logged in after init; see core restore: line)';

const String restoreTokenRefusedLine = 'restore: server refused the token';

String restoreOtherErrorLine(String dbPath, Object error) =>
    'restore: failed path=$dbPath error=$error';

/// The start-up step that opens the store or reads the accounts threw or timed
/// out; the start-up error screen follows.
String restoreStartupStepFailedLine(Object error) =>
    'restore: startup step failed error=${error.runtimeType}';

/// The persisted active account's store directory is gone, so start-up opened
/// the primary store instead (usually the sign-in form).
String restoreActiveStoreMissingLine(String chosen, String primary) =>
    'restore: active account store missing path=$chosen (falling back to $primary)';

/// The accounts prefs could not be read, so the primary store is used.
String restorePrefsUnavailableLine(Object error) =>
    'restore: accounts prefs unavailable error=${error.runtimeType} (using primary store)';

/// The persisted active-account index points outside the accounts list.
String restoreActiveIndexOutOfRangeLine(int index, int count) =>
    'restore: active account index $index outside $count account(s) (using primary store)';

/// The session was restored and the first sync could not reach the server: the
/// session is kept and the app stays signed in (offline), never the form.
String restoreKeptOfflineLine(String syncError) =>
    'restore: session kept, first sync failed (offline?) error=${_clip(syncError)}';

/// Start-up routed to the sign-in form because the core holds no session.
const String restoreSignInShownLine =
    'restore: sign-in form shown, the core holds no restored session';

/// Start-up routed to the chat shell without an account: the core holds no
/// session and the user had chosen to continue without one.
const String restoreLocalModeShownLine =
    'restore: chat shell without an account shown, the user chose to continue without one';

/// The core's own restore failure line, mirrored: the core logs to stderr and
/// an in-memory ring only, which a Windows GUI process never shows.
String? restoreCoreLine(String ringText) {
  final i = ringText.indexOf('restore:');
  if (i < 0) return null;
  return 'restore: core says${_clip(ringText.substring(i + 'restore:'.length))}';
}

String _clip(String s) {
  final one = s.replaceAll(RegExp(r'\s+'), ' ');
  return one.length <= 200 ? one : '${one.substring(0, 200)}...';
}

const String restoreOkLine = 'restore: ok';
