// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-local storage for the agent: the API key in secure storage (same
/// mechanism as the app lock and store key), the conversation in
/// SharedPreferences. Nothing here talks to a homeserver. Failures are logged
/// without any value and swallowed.
class AgentStore extends ChangeNotifier {
  AgentStore({FlutterSecureStorage? secure})
    : _secure = secure ?? const FlutterSecureStorage();

  /// Replaced by tests; production uses the real store.
  static AgentStore instance = AgentStore();

  static const _keyName = 'agent_api_key_v1';
  static const _historyName = 'agent_history_v1';
  final FlutterSecureStorage _secure;

  Future<String?> readKey() async {
    try {
      final k = await _secure.read(key: _keyName);
      return (k == null || k.isEmpty) ? null : k;
    } catch (e) {
      debugPrint('AgentStore.readKey failed: ${e.runtimeType}');
      return null;
    }
  }

  Future<bool> hasKey() async => (await readKey()) != null;

  Future<void> saveKey(String key) async {
    try {
      await _secure.write(key: _keyName, value: key.trim());
    } catch (e) {
      debugPrint('AgentStore.saveKey failed: ${e.runtimeType}');
    }
    notifyListeners();
  }

  Future<void> removeKey() async {
    try {
      await _secure.delete(key: _keyName);
    } catch (e) {
      debugPrint('AgentStore.removeKey failed: ${e.runtimeType}');
    }
    notifyListeners();
  }

  Future<List<AgentMessage>> loadHistory() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_historyName);
      if (raw == null) return [];
      return [
        for (final j in jsonDecode(raw) as List)
          AgentMessage.fromJson(Map<String, dynamic>.from(j as Map)),
      ];
    } catch (e) {
      debugPrint('AgentStore.loadHistory failed: ${e.runtimeType}');
      return [];
    }
  }

  Future<void> saveHistory(List<AgentMessage> h) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        _historyName,
        jsonEncode([for (final m in h) m.toJson()]),
      );
    } catch (e) {
      debugPrint('AgentStore.saveHistory failed: ${e.runtimeType}');
    }
  }

  /// Masked form for display: never the full key.
  static String mask(String key) {
    if (key.length <= 8) return '••••';
    return '${key.substring(0, 3)}••••••${key.substring(key.length - 4)}';
  }
}
