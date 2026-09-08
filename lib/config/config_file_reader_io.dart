// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

/// Native (Android/iOS/Linux/macOS/Windows) build of [readLocalConfigJson] —
/// see config_file_reader.dart. REQ-AUTH-019 names config.json as one of two
/// ways an administrator can configure a custom homeserver list; before this,
/// `AppSettings.init` only ever read it `if (kIsWeb)` (a plain relative HTTP
/// GET, which only makes sense inside a browser), so on every other platform
/// config.json had no effect no matter where it was placed — advanced
/// users/admins on desktop, the platform where "drop a config.json next to
/// the binary" is a normal deployment pattern, had only the in-app settings
/// dialog to fall back on.
///
/// Checks, in order, the current working directory and the directory
/// containing the running executable — covering both "launched from its own
/// install directory" (the common desktop-app case) and "launched via a
/// wrapper/symlink from elsewhere" (Platform.resolvedExecutable still points
/// at the real binary's location). Best-effort: any missing file or read/
/// parse failure just means no config.json was found, exactly like the
/// existing web loader's own best-effort behavior (AppSettings.init's
/// try/catch).
Future<String?> readLocalConfigJson() async {
  final candidates = <String>{
    '${Directory.current.path}/config.json',
    '${File(Platform.resolvedExecutable).parent.path}/config.json',
  };
  for (final path in candidates) {
    try {
      final file = File(path);
      if (await file.exists()) return await file.readAsString();
    } catch (_) {
      // Best-effort — try the next candidate / fall back to defaults.
    }
  }
  return null;
}
