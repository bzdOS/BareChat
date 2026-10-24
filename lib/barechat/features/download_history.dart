// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: A persisted, revisitable record of files BareChat has saved to
/// device storage (REQ-MEDIA-037, issues #3214/#3331: "Open file" from a
/// download notification/history should launch the right app), plus the
/// actual "open with the right app" action itself.
///
/// [DownloadHistory.record] is called from
/// features/image_download.dart's saveImageToDisk/saveLocalFileToDisk —
/// the two functions that already cover every "save this media to disk"
/// call site in the app (fullscreen viewer, message bubble's "Save
/// image"/"Save file") — so every successful save is automatically
/// recorded with no per-call-site wiring needed.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:open_filex/open_filex.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One saved file: where it landed on disk, its original name, and when.
class DownloadEntry {
  final String path;
  final String filename;
  final String mimeType;
  final int savedAtMs;

  const DownloadEntry({
    required this.path,
    required this.filename,
    required this.mimeType,
    required this.savedAtMs,
  });

  DateTime get savedAt => DateTime.fromMillisecondsSinceEpoch(savedAtMs);

  Map<String, dynamic> toJson() => {
    'path': path,
    'filename': filename,
    'mimeType': mimeType,
    'savedAtMs': savedAtMs,
  };

  factory DownloadEntry.fromJson(Map<String, dynamic> json) => DownloadEntry(
    path: json['path']?.toString() ?? '',
    filename: json['filename']?.toString() ?? '',
    mimeType: json['mimeType']?.toString() ?? '',
    savedAtMs: json['savedAtMs'] is num
        ? (json['savedAtMs'] as num).toInt()
        : 0,
  );
}

class DownloadHistory {
  DownloadHistory._();

  static const _prefsKey = 'download_history';
  // A history is a convenience, not a database — cap it so a long-lived
  // install doesn't grow an ever-longer SharedPreferences string list.
  static const _maxEntries = 200;

  /// All recorded downloads, newest first.
  static Future<List<DownloadEntry>> list() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_prefsKey) ?? const [];
    final entries = <DownloadEntry>[];
    for (final line in raw) {
      try {
        entries.add(
          DownloadEntry.fromJson(jsonDecode(line) as Map<String, dynamic>),
        );
      } catch (_) {
        // Skip a corrupt line rather than losing the whole history.
      }
    }
    return entries;
  }

  /// Records a successful save. Best-effort: a failure to persist the
  /// record must never make the save itself look like it failed, so this
  /// never throws.
  static Future<void> record(
    String path,
    String filename,
    String mimeType,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_prefsKey) ?? const [];
      final entry = DownloadEntry(
        path: path,
        filename: filename,
        mimeType: mimeType,
        savedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      final updated = [
        jsonEncode(entry.toJson()),
        ...raw,
      ].take(_maxEntries).toList();
      await prefs.setStringList(_prefsKey, updated);
    } catch (_) {}
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
  }

  static Future<void> removeAt(String path, int savedAtMs) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_prefsKey) ?? const [];
    final updated = raw.where((line) {
      try {
        final e = DownloadEntry.fromJson(
          jsonDecode(line) as Map<String, dynamic>,
        );
        return !(e.path == path && e.savedAtMs == savedAtMs);
      } catch (_) {
        return true;
      }
    }).toList();
    await prefs.setStringList(_prefsKey, updated);
  }

  /// Launches [path] in whatever app the OS resolves for its file type
  /// (REQ-MEDIA-037's "Open file" action) — `open_filex` covers every
  /// platform BareChat ships (native view-intent on Android/iOS, shelling
  /// out to `open`/`start`/`xdg-open` on macOS/Windows/Linux, and a
  /// browser-download fallback on web), so there's a single code path
  /// rather than a per-platform branch here. Returns false (never throws)
  /// on any failure — a missing/moved file, no app registered for the
  /// type, or the shell-out itself failing.
  static Future<bool> open(String path) async {
    try {
      final result = await OpenFilex.open(path);
      return result.type == ResultType.done;
    } catch (e) {
      debugPrint('DownloadHistory.open failed for $path: $e');
      return false;
    }
  }
}
