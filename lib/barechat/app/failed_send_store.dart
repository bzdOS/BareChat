// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// One text message whose send was given up on (a non-recoverable error that
/// is NOT a durably queued send), kept on disk so it survives reopening the
/// room and restarting the app.
class FailedSend {
  final String id;
  final String body;
  final String messageType;
  final int createdAtMs;
  const FailedSend({
    required this.id,
    required this.body,
    required this.messageType,
    required this.createdAtMs,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'body': body,
    'msgtype': messageType,
    'ts': createdAtMs,
  };

  static FailedSend? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'];
    final body = j['body'];
    if (id is! String || body is! String) return null;
    return FailedSend(
      id: id,
      body: body,
      messageType: j['msgtype'] is String ? j['msgtype'] as String : 'm.text',
      createdAtMs: (j['ts'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Local persistence for [FailedSend]s, one secure-storage entry per
/// (account, room). The text of an unsent message must never sit on disk in
/// the clear if it can be avoided (this is an end-to-end encrypted
/// messenger), so it goes to the platform secure storage (Android
/// Keystore-backed, libsecret on Linux), the same place the at-rest store key
/// lives, and not to SharedPreferences.
///
/// Fallback: on Linux without an unlocked Secret Service (a session with no
/// keyring) every secure-storage call throws, and the unsent text would be
/// lost silently on restart. Only when a secure-storage write FAILS, the text
/// is written instead to one file per account in the application support
/// directory (private to the user's profile, not world-readable by default).
/// It is NOT encrypted: this weakening applies only while the secret store is
/// unavailable, and the entry moves back to secure storage (and the file entry
/// is dropped) as soon as a later write succeeds. Reads merge both sources;
/// removing a send or an account clears both.
///
/// Every method is best-effort: a storage failure is logged and swallowed so a
/// send path never throws because of it.
class FailedSendStore {
  const FailedSendStore._();

  static const _storage = FlutterSecureStorage();
  static const _prefix = 'failed_sends_v1|';

  /// Tests point the fallback files at a temp directory.
  @visibleForTesting
  static Directory? fallbackDirOverride;

  static String _userPrefix(String? userId) => '$_prefix${userId ?? ''}|';

  static String _key(String? userId, String roomId) =>
      '${_userPrefix(userId)}$roomId';

  static Future<File> _fallbackFile(String? userId) async {
    final base = fallbackDirOverride ?? await getApplicationSupportDirectory();
    // FNV-1a 64: a bounded file name for any user id; the id is stored inside
    // the file and checked on read, so a collision cannot mix accounts.
    var h = 0xcbf29ce484222325;
    for (final b in utf8.encode(userId ?? '')) {
      h = ((h ^ b) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    final name = h.toUnsigned(64).toRadixString(16).padLeft(16, '0');
    return File(
      '${base.path}${Platform.pathSeparator}failed_sends'
      '${Platform.pathSeparator}$name.json',
    );
  }

  static Future<Map<String, dynamic>> _readFallback(
    String? userId,
    File f,
  ) async {
    if (!await f.exists()) return {};
    final j = jsonDecode(await f.readAsString());
    if (j is! Map || j['user'] != (userId ?? '')) return {};
    final rooms = j['rooms'];
    return rooms is Map ? Map<String, dynamic>.from(rooms) : {};
  }

  static Future<void> _writeFallback(
    String? userId,
    File f,
    Map<String, dynamic> rooms,
  ) async {
    if (rooms.isEmpty) {
      if (await f.exists()) await f.delete();
      return;
    }
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode({'user': userId ?? '', 'rooms': rooms}));
    await tmp.rename(f.path);
  }

  static List<FailedSend> _decode(Object? list) {
    if (list is! List) return const [];
    return [for (final j in list) ?FailedSend.fromJson(j)];
  }

  static Future<List<FailedSend>> _loadSecure(
    String? userId,
    String roomId,
  ) async {
    try {
      final raw = await _storage.read(key: _key(userId, roomId));
      if (raw == null || raw.isEmpty) return const [];
      return _decode(jsonDecode(raw));
    } catch (e) {
      debugPrint('FailedSendStore.load (secure storage) failed: $e');
      return const [];
    }
  }

  static Future<List<FailedSend>> _loadFallback(
    String? userId,
    String roomId,
  ) async {
    try {
      final rooms = await _readFallback(userId, await _fallbackFile(userId));
      return _decode(rooms[roomId]);
    } catch (e) {
      debugPrint('FailedSendStore.load (fallback file) failed: $e');
      return const [];
    }
  }

  static Future<List<FailedSend>> load(String? userId, String roomId) async {
    final merged = <String, FailedSend>{};
    for (final f in await _loadSecure(userId, roomId)) {
      merged[f.id] = f;
    }
    for (final f in await _loadFallback(userId, roomId)) {
      merged.putIfAbsent(f.id, () => f);
    }
    return merged.values.toList();
  }

  static Future<void> _save(
    String? userId,
    String roomId,
    List<FailedSend> items,
  ) async {
    final k = _key(userId, roomId);
    var secureOk = true;
    try {
      if (items.isEmpty) {
        await _storage.delete(key: k);
      } else {
        await _storage.write(
          key: k,
          value: jsonEncode([for (final f in items) f.toJson()]),
        );
      }
    } catch (e) {
      secureOk = false;
      debugPrint(
        'FailedSendStore: secure storage unavailable, '
        'using the app-directory fallback: $e',
      );
    }
    try {
      final f = await _fallbackFile(userId);
      final rooms = await _readFallback(userId, f);
      if (secureOk || items.isEmpty) {
        rooms.remove(roomId);
      } else {
        rooms[roomId] = [for (final i in items) i.toJson()];
      }
      await _writeFallback(userId, f, rooms);
    } catch (e) {
      debugPrint('FailedSendStore: fallback file failed: $e');
    }
  }

  /// Adds [item], replacing any entry with the same id.
  static Future<void> add(
    String? userId,
    String roomId,
    FailedSend item,
  ) async {
    try {
      final items = (await load(userId, roomId)).toList()
        ..removeWhere((f) => f.id == item.id);
      items.add(item);
      await _save(userId, roomId, items);
    } catch (e) {
      debugPrint('FailedSendStore.add failed: $e');
    }
  }

  static Future<void> remove(String? userId, String roomId, String id) async {
    try {
      final items = (await load(userId, roomId)).toList();
      final before = items.length;
      items.removeWhere((f) => f.id == id);
      if (items.length != before) await _save(userId, roomId, items);
    } catch (e) {
      debugPrint('FailedSendStore.remove failed: $e');
    }
  }

  /// Drops every saved failed send of [userId], in all rooms, from secure
  /// storage and from the fallback file: for sign-out / account removal, so
  /// unsent text does not outlive the account.
  static Future<void> clearForUser(String userId) async {
    try {
      final all = await _storage.readAll();
      final prefix = _userPrefix(userId);
      for (final k in all.keys.where((k) => k.startsWith(prefix)).toList()) {
        await _storage.delete(key: k);
      }
    } catch (e) {
      debugPrint('FailedSendStore.clearForUser (secure storage) failed: $e');
    }
    try {
      final f = await _fallbackFile(userId);
      if (await f.exists()) await f.delete();
    } catch (e) {
      debugPrint('FailedSendStore.clearForUser (fallback file) failed: $e');
    }
  }
}
