// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: A persisted, searchable record of files BareChat has attached
/// from local device storage (REQ-FIND-004, issue #11: "The share screen
/// needs a search box") — used to back an in-app "recent files" list shown
/// before the native OS file picker, with a search box BareChat itself
/// controls (the native picker's own search, if any, is entirely outside
/// this app's control and not guaranteed on every platform). Mirrors
/// features/download_history.dart's shape/persistence pattern.
import 'package:barechat/barechat/features/record_list.dart';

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

  static final _records = RecordList(
    kind: 'sent_file',
    prefsKey: 'sent_file_history',
    maxEntries: 100,
    timeKey: 'sentAtMs',
  );

  /// All recorded attachments, newest first.
  static Future<List<SentFileEntry>> list() async =>
      [for (final j in await _records.list()) SentFileEntry.fromJson(j)];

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
    await _records.add(
      SentFileEntry(
        path: path,
        filename: filename,
        mimeType: mimeType,
        sentAtMs: DateTime.now().millisecondsSinceEpoch,
      ).toJson(),
      replaces: (j) => j['path'] == path,
    );
  }

  static Future<void> clear() => _records.clear();

  static Future<void> removeAt(String path) =>
      _records.removeWhere((j) => j['path'] == path);
}
