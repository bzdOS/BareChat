// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_ACCOUNT_RECORD
/// purpose: The on-disk shape of one signed-in account (`userId` +
///   `homeserver` + `dbPath`, joined by [kAccountRecordSeparator] in the
///   `accounts` SharedPreferences list) and the one pure lookup every reader
///   of that list needs.
/// intent: Keep the record format in ONE place. AccountManager writes it;
///   BareChatBackend.init() reads it back to restore the homeserver of a
///   session that was restored from disk rather than created by a login()
///   call in this process. Importing account_manager.dart from
///   barechat_backend.dart to reuse its constants would make those two files
///   import each other, so the format lives here instead.
/// END_ACCOUNT_RECORD

import 'dart:io';

/// SharedPreferences key holding the list of account records.
const String kAccountRecordsPrefKey = 'accounts';

/// Joins the three fields of one account record. U+0001 never occurs in a
/// userId, URL or filesystem path.
const String kAccountRecordSeparator = '\u0001';

/// Build one record line in the format [persistedHomeserverFor] reads.
String encodeAccountRecord({
  required String userId,
  required String homeserver,
  required String dbPath,
}) =>
    '$userId$kAccountRecordSeparator$homeserver$kAccountRecordSeparator$dbPath';

/// The homeserver recorded for the account owning [dbPath], or — when no
/// record matches that store — for [userId].
///
/// Returns null when neither matches or the matched record carries an empty
/// homeserver (an account added by an older build, or one whose login path
/// never recorded one), so a caller can leave its own value alone instead of
/// storing an empty string.
///
/// Matching is by [dbPath] first, deliberately: an install can hold several
/// accounts, and the store path is the only key that identifies *which* one a
/// restored session belongs to. Only when NO record claims that store does it
/// fall back to [userId] — which stays correct when the store was re-created
/// after a wipe or its path scheme changed between app versions, and wrong
/// only for a session whose userId matches no record at all (then null).
String? persistedHomeserverFor(
  List<String> records, {
  String? dbPath,
  String? userId,
}) {
  String? byUserId;
  for (final line in records.reversed) {
    final parts = line.split(kAccountRecordSeparator);
    if (parts.length < 2) continue;
    final homeserver = parts[1];
    if (homeserver.isEmpty) continue;
    if (parts.length > 2 &&
        dbPath != null &&
        dbPath.isNotEmpty &&
        parts[2] == dbPath) {
      return homeserver;
    }
    if (byUserId == null &&
        userId != null &&
        userId.isNotEmpty &&
        parts[0] == userId) {
      byUserId = homeserver;
    }
  }
  return byUserId;
}

// START_REBASE_DB_PATH
// purpose: map a recorded absolute store path onto the current data directory.
// intent: the account list stores absolute paths; after the home directory was
//   moved or renamed the recorded path points into a directory that no longer
//   exists while the store itself sits under the current data directory.
// input: recorded (path as stored), docsDir (current data directory).
// output: [recorded] when it exists or no moved copy exists, else `<docsDir>/<last segment of recorded>`.
// sideEffects: reads the file system.
// END_REBASE_DB_PATH
String rebaseDbPath(String recorded, String docsDir) {
  if (FileSystemEntity.typeSync(recorded) != FileSystemEntityType.notFound) {
    return recorded;
  }
  final name = recorded.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull;
  if (name == null) return recorded;
  final moved = '$docsDir/$name';
  if (FileSystemEntity.typeSync(moved) != FileSystemEntityType.notFound) {
    return moved;
  }
  return recorded;
}
