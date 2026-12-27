// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// The one place that asks the system where the app's directories are. On Linux
/// path_provider answers documents and downloads by running `xdg-user-dir` and
/// waiting for it on the UI thread, so each directory is asked for once. A
/// system without that program answers from the file the program itself reads.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

class AppDirs {
  static final Map<String, Future<Directory?>> _asked =
      <String, Future<Directory?>>{};

  static Future<Directory> documents() async =>
      (await _once('documents', _documents))!;

  static Future<Directory> support() async =>
      (await _once('support', getApplicationSupportDirectory))!;

  static Future<Directory> temporary() async =>
      (await _once('temporary', _temporary))!;

  /// Null where the platform has no downloads directory.
  static Future<Directory?> downloads() => _once('downloads', _downloads);

  /// For tests: each sets up directories of its own.
  @visibleForTesting
  static void forget() {
    _asked.clear();
    environment = null;
  }

  /// The process environment; replaced by tests.
  @visibleForTesting
  static Map<String, String>? environment;

  /// On macOS the answer is the app's own folder among the caches, and the
  /// system does not make it: on a new install it is not there.
  static Future<Directory?> _temporary() async =>
      (await getTemporaryDirectory()).create(recursive: true);

  static Future<Directory?> _documents() async {
    try {
      return await getApplicationDocumentsDirectory();
    } on MissingPlatformDirectoryException {
      final own = await _userDirectory('DOCUMENTS');
      if (own == null) rethrow;
      return own;
    }
  }

  static Future<Directory?> _downloads() async =>
      await getDownloadsDirectory() ?? await _userDirectory('DOWNLOAD');

  // START_USER_DIRECTORY
  /// purpose: what `xdg-user-dir <name>` would print, for a Linux system that
  ///   does not have the program.
  /// intent: the same file and the same `$HOME` fallback as the program, so data
  ///   stays where it is when the program is installed or removed later.
  /// input: name - the XDG name, `DOCUMENTS` or `DOWNLOAD`.
  /// output: the directory; null off Linux or with no HOME.
  /// sideEffects: reads user-dirs.dirs.
  static Future<Directory?> _userDirectory(String name) async {
    final env = environment ?? Platform.environment;
    final home = env['HOME'] ?? '';
    if (!Platform.isLinux || home.isEmpty) return null;
    final configured = env['XDG_CONFIG_HOME'] ?? '';
    final config = configured.isEmpty ? '$home/.config' : configured;
    var path = home;
    final file = File('$config/user-dirs.dirs');
    if (await file.exists()) {
      final line = RegExp('^\\s*XDG_${name}_DIR="(.*)"\\s*\$');
      for (final text in await file.readAsLines()) {
        final value = line
            .firstMatch(text)
            ?.group(1)
            ?.replaceFirst(RegExp(r'^\$HOME(?=/|$)'), home);
        if (value == null) continue;
        path = value.startsWith('/') ? value : home;
      }
    }
    return Directory(path);
  }
  // END_USER_DIRECTORY

  static Future<Directory?> _once(
    String name,
    Future<Directory?> Function() ask,
  ) {
    final known = _asked[name];
    if (known != null) return known;
    final answer = ask();
    _asked[name] = answer;
    // A failure is not an answer: the next caller asks again.
    answer.then<void>(
      (_) {},
      onError: (Object _) {
        _asked.remove(name);
      },
    );
    return answer;
  }
}
