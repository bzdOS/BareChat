// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:math';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/app/secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-local storage for the agent: the API key in secure storage (same
/// mechanism as the app lock and store key), the conversation in
/// SharedPreferences. Nothing here talks to a homeserver. Failures are logged
/// without any value; writes report success or failure to the caller.
class AgentStore extends ChangeNotifier {
  AgentStore({FlutterSecureStorage? secure})
    : _secure = secure ?? openSecureStorage();

  /// Replaced by tests; production uses the real store.
  static AgentStore instance = AgentStore();

  static const _historyName = 'agent_history_v1';
  static const providerPref = 'agent_provider_v1';
  static const modelPref = 'agent_model_v1';
  static const effortPref = 'agent_effort_v1';
  static const customBasePref = 'agent_custom_base_v1';
  static const sessionPref = 'agent_session_v1';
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

  /// purpose: Write the API key of one provider and prove it was stored.
  /// input: key (trimmed before writing); provider.
  /// output: bool - true only when the key read back equals the one written; false on a thrown write or a write that silently stored nothing.
  /// sideEffects: writes secure storage; notifies listeners. The key is never logged.
  Future<bool> saveKey(
    String key, [
    AgentProvider provider = AgentProvider.anthropic,
  ]) async {
    final v = key.trim();
    var ok = false;
    try {
      await _secure.write(key: provider.keyName, value: v);
      ok = (await _secure.read(key: provider.keyName)) == v;
    } catch (e) {
      debugPrint('AgentStore.saveKey failed: ${e.runtimeType}');
    }
    notifyListeners();
    return ok;
  }

  /// purpose: Delete the API key of one provider.
  /// input: provider.
  /// output: bool - false when the delete threw or the key is still readable afterwards.
  /// sideEffects: deletes from secure storage; notifies listeners.
  Future<bool> removeKey([
    AgentProvider provider = AgentProvider.anthropic,
  ]) async {
    var ok = false;
    try {
      await _secure.delete(key: provider.keyName);
      ok = (await _secure.read(key: provider.keyName)) == null;
    } catch (e) {
      debugPrint('AgentStore.removeKey failed: ${e.runtimeType}');
    }
    notifyListeners();
    return ok;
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

  Future<bool> saveEffort(AgentEffort effort) async {
    var ok = false;
    try {
      final p = await SharedPreferences.getInstance();
      ok = await p.setString(effortPref, effort.name);
    } catch (e) {
      debugPrint('AgentStore.saveEffort failed: ${e.runtimeType}');
    }
    notifyListeners();
    return ok;
  }

  /// purpose: Save the default provider/model/base (settings page); chats without their own choice start from it.
  /// input: provider; model; customBase.
  /// output: bool - false when a preferences write failed.
  /// sideEffects: writes SharedPreferences; notifies listeners.
  Future<bool> saveSelection(
    AgentProvider provider,
    String? model,
    String? customBase,
  ) async {
    var ok = false;
    try {
      final p = await SharedPreferences.getInstance();
      ok = await p.setString(providerPref, provider.id);
      ok = _clean(model) == null
          ? await p.remove(modelPref) && ok
          : await p.setString(modelPref, _clean(model)!) && ok;
      ok = _clean(customBase) == null
          ? await p.remove(customBasePref) && ok
          : await p.setString(customBasePref, _clean(customBase)!) && ok;
    } catch (e) {
      debugPrint('AgentStore.saveSelection failed: ${e.runtimeType}');
      ok = false;
    }
    notifyListeners();
    return ok;
  }

  static String? _clean(String? s) {
    final t = s?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  static const chatSelectionPrefix = 'agent_selection_v1.';

  /// purpose: Provider/model/base of one conversation (REQ-MISC-038); a chat with no choice of its own gets the saved default (agent_provider_v1/agent_model_v1), so choices made before per-chat selection survive.
  /// input: sessionId - id from [loadSessionId].
  /// output: AgentSelection.
  /// sideEffects: none.
  Future<AgentSelection> loadChatSelection(String sessionId) async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('$chatSelectionPrefix$sessionId');
      if (raw != null) {
        final j = jsonDecode(raw) as Map;
        final id = j['provider'] as String?;
        return AgentSelection(
          id == null ? null : AgentProvider.byId(id),
          j['model'] as String?,
          j['customBase'] as String?,
        );
      }
    } catch (e) {
      debugPrint('AgentStore.loadChatSelection failed: ${e.runtimeType}');
    }
    return loadSelection();
  }

  /// purpose: Remember the provider/model chosen in one conversation.
  /// input: sessionId; provider; model; customBase.
  /// output: bool - false when the write failed.
  /// sideEffects: writes `agent_selection_v1.<sessionId>`; notifies listeners.
  Future<bool> saveChatSelection(
    String sessionId,
    AgentProvider provider,
    String? model,
    String? customBase,
  ) async {
    var ok = false;
    try {
      final p = await SharedPreferences.getInstance();
      ok = await p.setString(
        '$chatSelectionPrefix$sessionId',
        jsonEncode({
          'provider': provider.id,
          'model': _clean(model),
          'customBase': _clean(customBase),
        }),
      );
    } catch (e) {
      debugPrint('AgentStore.saveChatSelection failed: ${e.runtimeType}');
    }
    notifyListeners();
    return ok;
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

  /// purpose: Stable id of the current agent conversation (sent to OpenCode Go as x-opencode-session); created on first use and kept across restarts.
  /// input: none.
  /// output: the id as a String - 32 hex chars (128 bit).
  /// sideEffects: writes agent_session_v1 when none is stored yet.
  Future<String> loadSessionId() async {
    try {
      final p = await SharedPreferences.getInstance();
      final id = p.getString(sessionPref);
      if (id != null && id.isNotEmpty) return id;
      final fresh = _newSessionId();
      await p.setString(sessionPref, fresh);
      return fresh;
    } catch (e) {
      debugPrint('AgentStore.loadSessionId failed: ${e.runtimeType}');
      return _newSessionId();
    }
  }

  /// purpose: Start a new conversation id; called when the conversation is cleared.
  /// input: none.
  /// output: the id as a String - the new id.
  /// sideEffects: overwrites agent_session_v1.
  Future<String> resetSessionId() async {
    final fresh = _newSessionId();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(sessionPref, fresh);
    } catch (e) {
      debugPrint('AgentStore.resetSessionId failed: ${e.runtimeType}');
    }
    return fresh;
  }

  static String _newSessionId() {
    final r = Random.secure();
    return [
      for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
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
