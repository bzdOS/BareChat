// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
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

  static const _historyName = 'agent_history_v1';
  static const providerPref = 'agent_provider_v1';
  static const modelPref = 'agent_model_v1';
  static const effortPref = 'agent_effort_v1';
  static const customBasePref = 'agent_custom_base_v1';
  final FlutterSecureStorage _secure;

  /// Key of one provider (REQ-MISC-035); anthropic is the pre-existing slot.
  Future<String?> readKey([
    AgentProvider provider = AgentProvider.anthropic,
  ]) async {
    try {
      final k = await _secure.read(key: provider.keyName);
      return (k == null || k.isEmpty) ? null : k;
    } catch (e) {
      debugPrint('AgentStore.readKey failed: ${e.runtimeType}');
      return null;
    }
  }

  Future<bool> hasKey([AgentProvider provider = AgentProvider.anthropic]) async =>
      (await readKey(provider)) != null;

  Future<void> saveKey(
    String key, [
    AgentProvider provider = AgentProvider.anthropic,
  ]) async {
    try {
      await _secure.write(key: provider.keyName, value: key.trim());
    } catch (e) {
      debugPrint('AgentStore.saveKey failed: ${e.runtimeType}');
    }
    notifyListeners();
  }

  Future<void> removeKey([
    AgentProvider provider = AgentProvider.anthropic,
  ]) async {
    try {
      await _secure.delete(key: provider.keyName);
    } catch (e) {
      debugPrint('AgentStore.removeKey failed: ${e.runtimeType}');
    }
    notifyListeners();
  }

  /// Selected provider, model and custom base (REQ-MISC-036). All null
  /// provider/model/base fields mean "nothing saved": callers fall back to
  /// anthropic + its default model.
  Future<AgentSelection> loadSelection() async {
    try {
      final p = await SharedPreferences.getInstance();
      final id = p.getString(providerPref);
      return AgentSelection(
        id == null ? null : AgentProvider.byId(id),
        p.getString(modelPref),
        p.getString(customBasePref),
      );
    } catch (e) {
      debugPrint('AgentStore.loadSelection failed: ${e.runtimeType}');
      return const AgentSelection(null, null, null);
    }
  }

  Future<AgentEffort> loadEffort() async {
    try {
      final p = await SharedPreferences.getInstance();
      return effortByName(p.getString(effortPref));
    } catch (e) {
      debugPrint('AgentStore.loadEffort failed: ${e.runtimeType}');
      return AgentEffort.auto;
    }
  }

  Future<void> saveEffort(AgentEffort effort) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(effortPref, effort.name);
    } catch (e) {
      debugPrint('AgentStore.saveEffort failed: ${e.runtimeType}');
    }
    notifyListeners();
  }

  Future<void> saveSelection(
    AgentProvider provider,
    String? model,
    String? customBase,
  ) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(providerPref, provider.id);
      if (model == null || model.trim().isEmpty) {
        await p.remove(modelPref);
      } else {
        await p.setString(modelPref, model.trim());
      }
      if (customBase == null || customBase.trim().isEmpty) {
        await p.remove(customBasePref);
      } else {
        await p.setString(customBasePref, customBase.trim());
      }
    } catch (e) {
      debugPrint('AgentStore.saveSelection failed: ${e.runtimeType}');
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

/// Saved provider choice; [provider] is null when the user never chose one.
class AgentSelection {
  final AgentProvider? provider;
  final String? model;
  final String? customBase;
  const AgentSelection(this.provider, this.model, this.customBase);
}
