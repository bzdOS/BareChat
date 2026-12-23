// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/app/account_record.dart';
import 'package:shared_preferences/shared_preferences.dart';

// START_LOCAL_DATA_RESET
// purpose: wipe the on-device account data when the app cannot open its store.
// intent: the start-up error screen needs a way out that does not depend on the
//   store opening: delete every account store under the data directory, the hub
//   with its key, and the registered accounts, so the next start shows the
//   sign-in screen.
// input: docsDir (the current data directory), prefs (the settings store), hub.
// output: Future completing once the stores are deleted and the account list is cleared.
// sideEffects: deletes `barechat.db` and `barechat_*.db` entries (directories or files) in docsDir; removes the hub directory and its secure-storage key; removes the `accounts` and `active_account` preference keys.
// END_LOCAL_DATA_RESET

final RegExp _storeName = RegExp(r'^barechat(_[^/\\]*)?\.db$');

Future<void> resetLocalData({
  required String docsDir,
  required SharedPreferences prefs,
  required HubCore hub,
}) async {
  final dir = Directory(docsDir);
  if (dir.existsSync()) {
    for (final entity in dir.listSync(followLinks: false)) {
      final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!_storeName.hasMatch(name)) continue;
      await entity.delete(recursive: true);
    }
  }
  await hub.forgetLocal();
  await prefs.remove(kAccountRecordsPrefKey);
  await prefs.remove('active_account');
}
