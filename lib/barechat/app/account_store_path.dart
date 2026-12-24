// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_ACCOUNT_STORE_PATH
/// purpose: Where an account's on-disk store lives, shared by the foreground
/// account manager and the background push isolate.
// END_ACCOUNT_STORE_PATH
import 'package:barechat/barechat/app/account_record.dart' show rebaseDbPath;
import 'package:barechat/barechat/app/restore_log.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// purpose: Resolve which account's on-disk db a background quick-action
/// (the background backend in `push_usecase.dart`) should act against, by
/// reading the same `'accounts'`/`'active_account'` SharedPreferences keys
/// `AccountManager.load` does — parsed the same way (each entry is
/// `userId` + a `\u0001` separator + `homeserver` + `\u0001` + `dbPath`,
/// see that method's own doc) —
/// without instantiating the full AccountManager singleton (a
/// foreground-lifecycle `ChangeNotifier` with UI wiring and side effects
/// like re-registering push instances/starting background sync sessions,
/// none of which belong in a killed-process background isolate).
///
/// [docsDirPath] is the resolved app-documents directory (the same one the
/// background backend already fetched via
/// `getApplicationDocumentsDirectory()` to build the fallback path) — reused
/// here rather than re-resolving it a second time, and also needed to
/// mirror `AccountManager._dbFor`'s own fallback for an older-format
/// persisted entry recorded before dbPath was part of it.
///
/// Falls back to the single/primary account's own default path
/// (`$docsDirPath/barechat.db`) in every case where there's nothing safely
/// more specific to resolve:
///  - no `'accounts'` list persisted at all (fresh install, or an install
///    that has never used multi-account) — REQ-PUSH-027's original,
///    still-correct behavior for the common single-account case;
///  - the persisted `'active_account'` index is out of bounds for the
///    current accounts list (e.g. `AccountManager.removeAccount` shrank it
///    since the index was last saved) — resolving that would either crash
///    or silently pick the wrong entry, so this is the same safe no-op as
///    the no-accounts case rather than either of those.
/// Otherwise resolves the active entry's own recorded dbPath (or, for an
/// older-format entry with no dbPath recorded, the same
/// `barechat_<userId.hashCode.abs()>.db` derivation `AccountManager._dbFor`
/// uses).
Future<String> resolveBackgroundDbPath(String docsDirPath) async {
  final primaryDbPath = '$docsDirPath/barechat.db';
  final SharedPreferences prefs;
  try {
    prefs = await SharedPreferences.getInstance();
  } catch (e) {
    debugPrint('PushUseCase: background SharedPreferences unavailable: $e');
    restoreLog(restorePrefsUnavailableLine(e));
    return primaryDbPath;
  }
  final raw = prefs.getStringList('accounts') ?? [];
  if (raw.isEmpty) return primaryDbPath;
  final activeIndex = prefs.getInt('active_account') ?? 0;
  if (activeIndex < 0 || activeIndex >= raw.length) {
    restoreLog(restoreActiveIndexOutOfRangeLine(activeIndex, raw.length));
    return primaryDbPath;
  }
  final parts = raw[activeIndex].split('\u0001');
  if (parts.length > 2 && parts[2].isNotEmpty) {
    return rebaseDbPath(parts[2], docsDirPath);
  }
  return '$docsDirPath/barechat_${parts[0].hashCode.abs()}.db';
}

/// The store to act from on a notification shown to [account]; null when that
/// cannot be told: an unknown account, or none recorded while there are two.
Future<String?> notificationDbPath(String docsDirPath, String? account) async {
  final prefs = await SharedPreferences.getInstance();
  final records = prefs.getStringList('accounts') ?? [];
  if (account == null) {
    return records.length > 1 ? null : resolveBackgroundDbPath(docsDirPath);
  }
  if (records.isEmpty) return resolveBackgroundDbPath(docsDirPath);
  for (final record in records) {
    final parts = record.split('\u0001');
    if (parts.first != account) continue;
    return parts.length > 2 && parts[2].isNotEmpty
        ? rebaseDbPath(parts[2], docsDirPath)
        : '$docsDirPath/barechat_${parts[0].hashCode.abs()}.db';
  }
  return null;
}
