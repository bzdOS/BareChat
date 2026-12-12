// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The agent's log.
//
// One JSON line per event in `agent-log.jsonl` in the app's documents directory
// (on macOS inside `~/Library/Containers/im.barechat/Data/Documents/`), also in
// a release build: the project is in alpha, and what the agent did or failed to
// do has to be readable afterwards, not guessed from a screenshot. The same
// line goes to the debug console.
//
// What a line may carry: names, counts, sizes, durations, kinds, status codes.
// Never an API key, never the text of a message, a reply or a tool result, and
// never the other side of a chat. [event] cuts every string to [maxFieldChars],
// but what goes in is the caller's duty: write the length of a text, not the
// text.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

class AgentLog {
  AgentLog._();

  static const fileName = 'agent-log.jsonl';

  /// Longest string a field keeps.
  static const maxFieldChars = 200;

  /// A log longer than this is moved to `agent-log.jsonl.1` at the next start.
  static const rotateBytes = 2 * 1024 * 1024;

  /// Lines held until [start] knows the directory; capped so that a directory
  /// that is never found does not grow a list for ever.
  static const _maxPending = 500;

  static IOSink? _sink;
  static String? _path;
  static final List<String> _pending = <String>[];

  /// Tests set this to read the events; the line is still written as usual.
  @visibleForTesting
  static void Function(Map<String, Object?> event)? tap;

  /// Where the log is written, or null before [start].
  static String? get path => _path;

  /// Opens the file in [dir] (rotating a long one) and writes what was held.
  /// Safe to call twice.
  static Future<void> start(String dir) async {
    if (_path != null) return;
    final path = '$dir${Platform.pathSeparator}$fileName';
    _path = path;
    try {
      final f = File(path);
      if (f.existsSync() && f.lengthSync() > rotateBytes) {
        f.renameSync('$path.1');
      }
      final sink = File(path).openWrite(mode: FileMode.writeOnlyAppend);
      sink.done.catchError((Object _) {
        _sink = null;
        return null;
      });
      _sink = sink;
    } catch (e) {
      debugPrint('AGENT log file not opened: ${e.runtimeType}');
    }
    for (final line in _pending) {
      _sink?.writeln(line);
    }
    _pending.clear();
    event('log', 'start', {'os': Platform.operatingSystem});
  }

  /// Closes the file and forgets the directory (tests).
  @visibleForTesting
  static Future<void> reset() async {
    final s = _sink;
    _sink = null;
    _path = null;
    _pending.clear();
    tap = null;
    try {
      await s?.flush();
      await s?.close();
    } catch (_) {}
  }

  /// One line: [area] is the part of the agent ("client", "tool", "store"),
  /// [name] what happened, [fields] the numbers and names that describe it.
  static void event(
    String area,
    String name, [
    Map<String, Object?> fields = const {},
  ]) => _write('info', area, name, fields);

  /// Something unexpected that the agent carried on after.
  static void warn(
    String area,
    String name, [
    Map<String, Object?> fields = const {},
  ]) => _write('warn', area, name, fields);

  /// Something that failed. [cause] is the exception: only its type is kept
  /// (the text of an exception can carry what the user wrote); pass anything
  /// else worth knowing as [fields].
  static void error(
    String area,
    String name, {
    Object? cause,
    Map<String, Object?> fields = const {},
  }) => _write('error', area, name, {
    if (cause != null) 'cause': cause.runtimeType.toString(),
    ...fields,
  });

  static void _write(
    String level,
    String area,
    String name,
    Map<String, Object?> fields,
  ) {
    final e = <String, Object?>{
      't': DateTime.now().toUtc().toIso8601String(),
      'lvl': level,
      'area': area,
      'ev': name,
      for (final f in fields.entries) f.key: _clean(f.value),
    };
    final String line;
    try {
      line = jsonEncode(e, toEncodable: (o) => o.toString());
    } catch (_) {
      return;
    }
    debugPrint('AGENT $line');
    tap?.call(e);
    final s = _sink;
    if (s != null) {
      try {
        s.writeln(line);
      } catch (_) {}
    } else if (_path == null && _pending.length < _maxPending) {
      _pending.add(line);
    }
  }

  static Object? _clean(Object? v) {
    if (v is String) {
      return v.length <= maxFieldChars
          ? v
          : '${v.substring(0, maxFieldChars)}…';
    }
    if (v is Map) {
      return {for (final e in v.entries) '${e.key}': _clean(e.value)};
    }
    if (v is Iterable) return [for (final x in v) _clean(x)];
    return v;
  }

  /// The numbers of a provider's `usage` object, flattened ("a.b": n). Only
  /// numbers: a provider that puts something else there adds nothing here.
  static Map<String, num> usageFields(Object? usage) {
    final out = <String, num>{};
    void walk(String prefix, Object? v, int depth) {
      if (v is num) {
        out[prefix] = v;
      } else if (v is Map && depth < 3) {
        for (final e in v.entries) {
          walk(
            prefix.isEmpty ? '${e.key}' : '$prefix.${e.key}',
            e.value,
            depth + 1,
          );
        }
      }
    }

    walk('', usage, 0);
    return out;
  }
}
