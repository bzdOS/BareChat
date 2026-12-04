// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_runner.dart';

/// Where the hub folder and the hubd binary are on this device.
class HubLocation {
  final String hubDir;
  final String hubdBin;
  final Map<String, String> env;
  const HubLocation(this.hubDir, this.hubdBin, this.env);
}

/// Order: HUBD_DIR (if the folder exists), $HOME/.hubd, the app's own hub
/// folder (needs .git), else null. Null too when hubd is not installed.
HubLocation? locateHub({
  Map<String, String>? environment,
  bool Function(String)? dirExists,
  bool Function(String)? fileExists,
  required String appHubDir,
  required String node,
}) {
  final env = environment ?? Platform.environment;
  final isDir = dirExists ?? (p) => Directory(p).existsSync();
  String? dir;
  final fromEnv = env['HUBD_DIR'];
  final home = env['HOME'];
  if (fromEnv != null && fromEnv.isNotEmpty && isDir(fromEnv)) {
    dir = fromEnv;
  } else if (home != null && home.isNotEmpty && isDir('$home/.hubd')) {
    dir = '$home/.hubd';
  } else if (isDir('$appHubDir/.git')) {
    dir = appHubDir;
  }
  if (dir == null) return null;
  final bin = HubConfig.locate('hubd', environment: env, exists: fileExists);
  if (bin == null) return null;
  return HubLocation(dir, bin, {
    'HUBD_DIR': dir,
    'HUBD_TEAM_DIR': dir,
    'HUBD_NODE': node,
    'HUBD_AGENT': 'barechat',
  });
}
