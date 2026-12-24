// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// The one place that asks the system where the app's directories are. On Linux
/// path_provider answers documents and downloads by running `xdg-user-dir` and
/// waiting for it on the UI thread, so each directory is asked for once.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

class AppDirs {
  static final Map<String, Future<Directory?>> _asked =
      <String, Future<Directory?>>{};

  static Future<Directory> documents() async =>
      (await _once('documents', getApplicationDocumentsDirectory))!;

  static Future<Directory> support() async =>
      (await _once('support', getApplicationSupportDirectory))!;

  static Future<Directory> temporary() async =>
      (await _once('temporary', getTemporaryDirectory))!;

  /// Null where the platform has no downloads directory.
  static Future<Directory?> downloads() =>
      _once('downloads', getDownloadsDirectory);

  /// For tests: each sets up directories of its own.
  @visibleForTesting
  static void forget() => _asked.clear();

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
