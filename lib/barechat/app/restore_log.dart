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

const String restoreOkLine = 'restore: ok';
