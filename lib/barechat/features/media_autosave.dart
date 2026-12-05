// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MEDIA_AUTOSAVE
/// purpose: Per-room automatic saving of incoming photos and videos to the
///   device gallery (REQ-MEDIA-067). Holds the room flag, decides which
///   events qualify, tracks what was already saved, and names the files;
///   fetching and the platform destination sit behind two small seams.
// END_MEDIA_AUTOSAVE
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AutoSaveKind { image, video }

/// Fetches the original bytes of [ev]'s attachment into a local file named
/// [name] and returns its path, or null on failure.
typedef AutoSaveFetcher =
    Future<String?> Function(String roomId, BCEvent ev, String name);

/// The platform destination. Returns true once the file is stored.
abstract class AutoSaveSink {
  Future<bool> save(String path, String name, AutoSaveKind kind);
}

/// Optional permission side of a sink: a sink that needs an OS permission
/// implements this next to [AutoSaveSink]; one that does not is treated as
/// always allowed.
abstract class AutoSaveAccess {
  /// Whether saving is allowed right now, without ever asking the user.
  Future<bool> hasAccess();

  /// Asks the user for the permission saving needs; true when granted. Only
  /// called from the room switch, never from the sync path.
  Future<bool> requestAccess();
}

class MediaAutoSave {
  MediaAutoSave({
    required Future<SharedPreferences> Function() prefs,
    required AutoSaveFetcher fetcher,
    required AutoSaveSink sink,
    required String? Function() ownUserId,
    int Function()? nowMs,
  }) : _prefs = prefs,
       _fetcher = fetcher,
       _sink = sink,
       _ownUserId = ownUserId,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Future<SharedPreferences> Function() _prefs;
  final AutoSaveFetcher _fetcher;
  final AutoSaveSink _sink;
  final String? Function() _ownUserId;
  final int Function() _nowMs;

  static const String enabledKeyPrefix = 'media_autosave:';
  static const String doneKeyPrefix = 'media_autosave_done:';
  static const int maxRemembered = 5000;

  final Set<String> _inflight = {};

  static String enabledKey(String roomId) => '$enabledKeyPrefix$roomId';
  static String doneKey(String roomId) => '$doneKeyPrefix$roomId';

  Future<bool> isEnabled(String roomId) async =>
      ((await _prefs()).getInt(enabledKey(roomId)) ?? 0) > 0;

  /// Turning it on records the moment, so only media that arrives after it is
  /// saved and a room's old history is never back-filled.
  Future<void> setEnabled(String roomId, bool on) async {
    final p = await _prefs();
    if (on) {
      await p.setInt(enabledKey(roomId), _nowMs());
    } else {
      await p.remove(enabledKey(roomId));
    }
  }

  /// The room switch: turning it on first asks the sink for gallery access
  /// and stays off when that is refused. Returns whether it is now on.
  Future<bool> enableWithAccess(String roomId) async {
    final s = _sink;
    if (s is AutoSaveAccess && !await (s as AutoSaveAccess).requestAccess()) {
      return false;
    }
    await setEnabled(roomId, true);
    return true;
  }

  /// Which kind of media [ev] is, or null when it is not an unredacted photo
  /// or video message.
  static AutoSaveKind? kindOf(BCEvent ev) {
    if (ev.redacted || ev.eventType != 'm.room.message') return null;
    switch (ev.messageType) {
      case 'm.image':
        return AutoSaveKind.image;
      case 'm.video':
        return AutoSaveKind.video;
    }
    return null;
  }

  /// A safe file name: the event body when it carries an extension, else a
  /// name built from the event id and the mimetype.
  static String fileName(BCEvent ev, AutoSaveKind kind) {
    final body = (ev.content?['filename'] ?? ev.body ?? '').toString();
    final clean = safeFileName(
      body,
      fallback: '',
    ).replaceAll(RegExp(r'^\.+'), '');
    if (RegExp(r'\.[A-Za-z0-9]{2,5}$').hasMatch(clean)) return clean;
    final info = ev.content?['info'];
    final mime = info is Map ? info['mimetype']?.toString() : null;
    final ext =
        _extForMime(mime) ?? (kind == AutoSaveKind.image ? 'jpg' : 'mp4');
    final id = ev.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final stem = clean.isNotEmpty
        ? clean
        : 'BareChat_${id.length > 12 ? id.substring(1, 13) : id}';
    return '$stem.$ext';
  }

  static String? _extForMime(String? mime) {
    switch (mime?.toLowerCase()) {
      case 'image/jpeg':
        return 'jpg';
      case 'image/png':
        return 'png';
      case 'image/gif':
        return 'gif';
      case 'image/webp':
        return 'webp';
      case 'image/heic':
        return 'heic';
      case 'video/mp4':
        return 'mp4';
      case 'video/quicktime':
        return 'mov';
      case 'video/webm':
        return 'webm';
    }
    return null;
  }

  /// Saves what qualifies among [events] of [roomId]; returns how many were
  /// stored. Own messages, redacted ones, events older than the moment the
  /// room switch was turned on, and events already saved are skipped. Never
  /// deletes anything, so a later redaction leaves the saved file alone.
  Future<int> handle(String roomId, List<BCEvent> events) async {
    if (events.isEmpty) return 0;
    final p = await _prefs();
    final since = p.getInt(enabledKey(roomId)) ?? 0;
    if (since <= 0) return 0;
    final me = _ownUserId();
    var saved = 0;
    bool? access;
    for (final ev in events) {
      final kind = kindOf(ev);
      if (kind == null) continue;
      if (ev.senderId == null || ev.senderId == me) continue;
      if (ev.originServerTs < since) continue;
      final key = '$roomId|${ev.id}';
      if (!_inflight.add(key)) continue;
      try {
        final done = (await _prefs()).getStringList(doneKey(roomId)) ?? [];
        if (done.contains(ev.id)) continue;
        // Sync path: only checks, never asks. Without access the event is
        // left undone so a later sync retries it.
        final s = _sink;
        access ??=
            s is! AutoSaveAccess || await (s as AutoSaveAccess).hasAccess();
        if (!access) continue;
        final name = fileName(ev, kind);
        final path = await _fetcher(roomId, ev, name);
        if (path == null) continue;
        bool ok;
        try {
          ok = await _sink.save(path, name, kind);
        } finally {
          _discardTemp(path);
        }
        if (!ok) continue;
        done.add(ev.id);
        final trimmed = done.length > maxRemembered
            ? done.sublist(done.length - maxRemembered)
            : done;
        await (await _prefs()).setStringList(doneKey(roomId), trimmed);
        saved++;
      } catch (e) {
        debugPrint('MediaAutoSave: ${ev.id} not saved: $e');
      } finally {
        _inflight.remove(key);
      }
    }
    return saved;
  }

  void _discardTemp(String path) {
    try {
      if (path.contains('barechat_autosave')) File(path).deleteSync();
    } catch (_) {}
  }
}

/// Android (MediaStore, album BareChat) and iOS (Photos, add-only) through
/// the `gal` plugin; Linux, Windows and macOS copy into Downloads/BareChat.
class PlatformAutoSaveSink implements AutoSaveSink, AutoSaveAccess {
  PlatformAutoSaveSink({
    Future<Directory> Function()? downloadsDir,
    @visibleForTesting bool? gallery,
    @visibleForTesting Future<bool> Function()? galHasAccess,
    @visibleForTesting Future<bool> Function()? galRequestAccess,
  }) : _downloadsDir = downloadsDir ?? _defaultDownloads,
       _gallery =
           gallery ?? (!kIsWeb && (Platform.isAndroid || Platform.isIOS)),
       _galHasAccess = galHasAccess ?? Gal.hasAccess,
       _galRequestAccess = galRequestAccess ?? Gal.requestAccess;

  final Future<Directory> Function() _downloadsDir;
  final bool _gallery;
  final Future<bool> Function() _galHasAccess;
  final Future<bool> Function() _galRequestAccess;

  @override
  Future<bool> hasAccess() async => !_gallery || await _galHasAccess();

  @override
  Future<bool> requestAccess() async {
    if (!_gallery) return true;
    return await _galHasAccess() || await _galRequestAccess();
  }

  static const String album = 'BareChat';

  static Future<Directory> _defaultDownloads() async =>
      await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();

  @override
  Future<bool> save(String path, String name, AutoSaveKind kind) async {
    if (_gallery) {
      if (!await _galHasAccess()) return false;
      if (kind == AutoSaveKind.image) {
        await Gal.putImage(path, album: album);
      } else {
        await Gal.putVideo(path, album: album);
      }
      return true;
    }
    final base = await _downloadsDir();
    final dir = Directory('${base.path}/$album');
    await dir.create(recursive: true);
    await File(path).copy(uniquePath(dir.path, name));
    return true;
  }

  @visibleForTesting
  static String uniquePath(String dir, String name) {
    var candidate = '$dir/$name';
    if (!File(candidate).existsSync()) return candidate;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    var n = 1;
    do {
      candidate = '$dir/${stem}_$n$ext';
      n++;
    } while (File(candidate).existsSync());
    return candidate;
  }
}

/// The production fetcher: plain attachments over HTTP with the session
/// token, encrypted ones through [decrypt] (the core's decrypted-media job).
AutoSaveFetcher buildAutoSaveFetcher({
  required String Function(String mxc) resolveMxc,
  required String? Function() accessToken,
  required Future<String?> Function(String jobId, String fileJson) decrypt,
  http.Client Function()? clientFactory,
}) {
  return (roomId, ev, name) async {
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/barechat_autosave');
    await dir.create(recursive: true);
    final dest = '${dir.path}/${ev.id.hashCode.toUnsigned(32)}_$name';
    final file = ev.content?['file'];
    if (file is Map) {
      // Not the bare event id: the open chat's bubble decrypts this attachment
      // under that id, and the core keeps one job slot per id (a second start
      // replaces the first, the first poll to read drops it: "no such job").
      final out = await decrypt(
        '${ev.id}:autosave',
        jsonEncode({...file.cast<String, dynamic>(), 'room_id': roomId}),
      );
      if (out == null) return null;
      await File(out).copy(dest);
      return dest;
    }
    final mxc = ev.content?['url']?.toString();
    if (mxc == null || mxc.isEmpty) return null;
    final token = accessToken();
    final client = (clientFactory ?? http.Client.new)();
    try {
      final req = http.Request('GET', Uri.parse(resolveMxc(mxc)));
      if (token != null && token.isNotEmpty) {
        req.headers['Authorization'] = 'Bearer $token';
      }
      final res = await client.send(req);
      if (res.statusCode != 200) {
        await res.stream.drain<void>();
        return null;
      }
      final out = await File(dest).open(mode: FileMode.write);
      try {
        await for (final chunk in res.stream) {
          await out.writeFrom(chunk);
        }
        await out.flush();
        await out.close();
      } catch (_) {
        try {
          await out.close();
        } catch (_) {}
        try {
          File(dest).deleteSync();
        } catch (_) {}
        rethrow;
      }
      return dest;
    } finally {
      client.close();
    }
  };
}
