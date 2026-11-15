// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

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
/// the clear (this is an end-to-end encrypted messenger), so it goes to the
/// platform secure storage (Android Keystore-backed), the same place the
/// at-rest store key lives, and not to SharedPreferences. Every method is
/// best-effort: a storage failure is logged and swallowed so a send path
/// never throws because of it.
class FailedSendStore {
  const FailedSendStore._();

  static const _storage = FlutterSecureStorage();
  static const _prefix = 'failed_sends_v1|';

  static String _userPrefix(String? userId) => '$_prefix${userId ?? ''}|';

  static String _key(String? userId, String roomId) =>
      '${_userPrefix(userId)}$roomId';

  static Future<List<FailedSend>> load(String? userId, String roomId) async {
    try {
      final raw = await _storage.read(key: _key(userId, roomId));
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return [for (final j in list) ?FailedSend.fromJson(j)];
    } catch (e) {
      debugPrint('FailedSendStore.load failed: $e');
      return const [];
    }
  }

  static Future<void> _save(
    String? userId,
    String roomId,
    List<FailedSend> items,
  ) async {
    final k = _key(userId, roomId);
    if (items.isEmpty) {
      await _storage.delete(key: k);
    } else {
      await _storage.write(
        key: k,
        value: jsonEncode([for (final f in items) f.toJson()]),
      );
    }
  }

  /// Adds [item], replacing any entry with the same id.
  static Future<void> add(String? userId, String roomId, FailedSend item) async {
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

  /// Drops every saved failed send of [userId], in all rooms: for sign-out /
  /// account removal, so unsent text does not outlive the account.
  static Future<void> clearForUser(String userId) async {
    try {
      final all = await _storage.readAll();
      final prefix = _userPrefix(userId);
      for (final k in all.keys.where((k) => k.startsWith(prefix)).toList()) {
        await _storage.delete(key: k);
      }
    } catch (e) {
      debugPrint('FailedSendStore.clearForUser failed: $e');
    }
  }
}
