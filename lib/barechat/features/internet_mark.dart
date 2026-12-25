// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: internet_mark
// PURPOSE: a file saved from a message carries the mark browsers put on a
//   download, so the system itself warns before it runs one: the
//   Zone.Identifier stream on Windows, the quarantine attribute on macOS.
// END_AI_HEADER

import 'dart:io';

import 'package:flutter/foundation.dart';

/// Tests name the system and take the place of the command.
@visibleForTesting
String? debugMarkSystem;

@visibleForTesting
Future<ProcessResult> Function(String, List<String>) markRunner = Process.run;

/// Marks the file at [path]. Best-effort: a volume without streams or
/// attributes leaves the file saved and unmarked.
Future<void> markFromInternet(String path) async {
  final system = debugMarkSystem ?? Platform.operatingSystem;
  try {
    if (system == 'windows') {
      await File(
        '$path:Zone.Identifier',
      ).writeAsString('[ZoneTransfer]\r\nZoneId=3\r\n');
    } else if (system == 'macos') {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      await markRunner('/usr/bin/xattr', [
        '-w',
        'com.apple.quarantine',
        '0081;${now.toRadixString(16)};BareChat;',
        path,
      ]);
    }
  } catch (e) {
    debugPrint('saved file not marked: $e');
  }
}
