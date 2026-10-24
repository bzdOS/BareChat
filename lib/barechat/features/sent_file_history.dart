// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: A persisted, searchable record of files BareChat has attached
/// from local device storage (REQ-FIND-004, issue #11: "The share screen
/// needs a search box") — used to back an in-app "recent files" list shown
/// before the native OS file picker, with a search box BareChat itself
/// controls (the native picker's own search, if any, is entirely outside
/// this app's control and not guaranteed on every platform). Mirrors
/// features/download_history.dart's shape/persistence pattern.
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// One previously-attached local file: where it lives on disk, its name,
/// mimetype and when it was last attached.
class SentFileEntry {
  final String path;
  final String filename;
  final String mimeType;
  final int sentAtMs;

  const SentFileEntry({
    required this.path,
    required this.filename,
    required this.mimeType,
    required this.sentAtMs,
  });

  DateTime get sentAt => DateTime.fromMillisecondsSinceEpoch(sentAtMs);

  Map<String, dynamic> toJson() => {
    'path': path,
    'filename': filename,
    'mimeType': mimeType,
    'sentAtMs': sentAtMs,
  };

  factory SentFileEntry.fromJson(Map<String, dynamic> json) => SentFileEntry(
    path: json['path']?.toString() ?? '',
    filename: json['filename']?.toString() ?? '',
    mimeType: json['mimeType']?.toString() ?? '',
    sentAtMs: json['sentAtMs'] is num ? (json['sentAtMs'] as num).toInt() : 0,
  );
}

class SentFileHistory {
  SentFileHistory._();

  static const _prefsKey = 'sent_file_history';
  // A history is a convenience, not a database — cap it so a long-lived
  // install doesn't grow an ever-longer SharedPreferences string list.
  static const _maxEntries = 100;

  /// All recorded attachments, newest first.
  static Future<List<SentFileEntry>> list() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_prefsKey) ?? const [];
    final entries = <SentFileEntry>[];
    for (final line in raw) {
      try {
        entries.add(
          SentFileEntry.fromJson(jsonDecode(line) as Map<String, dynamic>),
        );
      } catch (_) {
        // Skip a corrupt line rather than losing the whole history.
      }
    }
    return entries;
  }

  /// Records a successfully-attached local file so it can be found again
  /// quickly next time, without re-browsing the native picker. Re-attaching
  /// the same path replaces its old entry rather than duplicating it.
  /// Best-effort: a failure to persist the record must never make the
  /// attach itself look like it failed, so this never throws.
  static Future<void> record(
    String path,
    String filename,
    String mimeType,
  ) async {
    if (path.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_prefsKey) ?? const [];
      final deduped = raw.where((line) {
        try {
          return (jsonDecode(line) as Map<String, dynamic>)['path']
                  ?.toString() !=
              path;
        } catch (_) {
          // A corrupt line can't be compared, so play it safe and keep it
          // rather than guessing it's the duplicate being replaced — worst
          // case is one extra corrupt (already-unusable) entry, not losing
          // a real one.
          return true;
        }
      }).toList();
      final entry = SentFileEntry(
        path: path,
        filename: filename,
        mimeType: mimeType,
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      final updated = [
        jsonEncode(entry.toJson()),
        ...deduped,
      ].take(_maxEntries).toList();
      await prefs.setStringList(_prefsKey, updated);
    } catch (_) {}
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
  }

  static Future<void> removeAt(String path) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_prefsKey) ?? const [];
    final updated = raw.where((line) {
      try {
        return (jsonDecode(line) as Map<String, dynamic>)['path']?.toString() !=
            path;
      } catch (_) {
        // Same reasoning as record()'s dedup filter above: a corrupt line
        // can't be matched against [path], so it's kept rather than
        // possibly removing an unrelated entry by mistake.
        return true;
      }
    }).toList();
    await prefs.setStringList(_prefsKey, updated);
  }
}
