// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_DESKTOP_PREFS_STORE
/// purpose: Keep the preferences file of Linux and Windows without a disk
///   call on the UI isolate.
///
/// The stock stores of `shared_preferences` on these two rewrite the whole
/// file with `writeAsStringSync` on the caller's isolate: the truncation and
/// the flush at close wait for the file system, and under a busy disk the
/// window stands still for as long (hundreds of milliseconds per write).
///
/// Same file, same content and same keys as the stock stores, so nothing is
/// migrated. A write goes to a neighbour file and is renamed over the old one,
/// which also keeps the old content if the process dies in between. Changes
/// made while a write is running are written together by the next one; the
/// future of a change completes when a file containing it is in place.
///
/// A read that failed (the file is held by another process, no access) is not
/// remembered and not taken for empty preferences, so the next call reads
/// again and nothing is written over a file that was never read. A file that
/// was read but is not a JSON object (the stock stores write in place, a
/// process can die half way) is set aside as `<name>.bad`.
// END_DESKTOP_PREFS_STORE

// START_DESKTOP_PREFS_STORE_DECL
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';
// END_DESKTOP_PREFS_STORE_DECL

class DesktopPrefsStore extends SharedPreferencesStorePlatform {
  DesktopPrefsStore({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  static const String _fileName = 'shared_preferences.json';
  static const String _prefix = 'flutter.';

  static DesktopPrefsStore? _installed;

  final Future<Directory> Function() _directory;
  Future<Map<String, Object>>? _loading;
  Future<bool> _last = Future<bool>.value(true);
  Future<bool>? _queued;

  /// Number of times the file was replaced.
  @visibleForTesting
  int writes = 0;

  /// Takes over from the stock store on Linux and Windows; call before the
  /// first `SharedPreferences.getInstance()`.
  static void install() {
    if (!Platform.isLinux && !Platform.isWindows) return;
    SharedPreferencesStorePlatform.instance = _installed = DesktopPrefsStore();
  }

  /// Completes when every change made so far is on disk: the process must not
  /// end before that.
  static Future<void> settle() async => _installed?._last;

  Future<File> _file() async =>
      File('${(await _directory()).path}${Platform.pathSeparator}$_fileName');

  Future<Map<String, Object>> _values() =>
      _loading ??= _load().onError<Object>((e, stack) {
        _loading = null;
        Error.throwWithStackTrace(e, stack);
      });

  Future<Map<String, Object>> _load() async {
    final file = await _file();
    final List<int> bytes;
    try {
      bytes = await file.readAsBytes();
    } on PathNotFoundException {
      return <String, Object>{};
    }
    if (bytes.isEmpty) return <String, Object>{};
    try {
      final data = json.decode(utf8.decode(bytes));
      if (data is Map) return data.cast<String, Object>();
    } on FormatException {
      // Reported below; the exception quotes the content, so it is not logged.
    }
    await file.rename('${file.path}.bad');
    debugPrint(
      'Preferences file is damaged, kept as $_fileName.bad; starting empty',
    );
    return <String, Object>{};
  }

  Future<bool> _save() =>
      _queued ??= _last = _last.then((_) {
        // From here on a new change needs a write of its own.
        _queued = null;
        return _write();
      });

  Future<bool> _write() async {
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      final text = json.encode(await _values());
      final next = await File('${file.path}.tmp').writeAsString(text);
      try {
        await next.rename(file.path);
      } on FileSystemException {
        // Windows refuses to replace a file another process holds open.
        await file.writeAsString(text);
      }
      writes++;
      return true;
    } catch (e) {
      debugPrint('Error saving preferences to disk: $e');
      return false;
    }
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    (await _values())[key] = value;
    return _save();
  }

  @override
  Future<bool> remove(String key) async {
    (await _values()).remove(key);
    return _save();
  }

  @override
  Future<bool> clear() => clearWithPrefix(_prefix);

  @override
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    final filter = parameters.filter;
    (await _values()).removeWhere((key, _) => _matches(key, filter));
    return _save();
  }

  @override
  Future<Map<String, Object>> getAll() => getAllWithPrefix(_prefix);

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    final filter = parameters.filter;
    return Map<String, Object>.of(await _values())
      ..removeWhere((key, _) => !_matches(key, filter));
  }

  static bool _matches(String key, PreferencesFilter filter) =>
      key.startsWith(filter.prefix) &&
      (filter.allowList?.contains(key) ?? true);
}
