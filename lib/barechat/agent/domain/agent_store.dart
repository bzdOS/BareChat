// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/domain/text_cut.dart';
import 'package:barechat/barechat/agent/hub/hub_agent_tools.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/app/secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-local storage for the agent: the API key in secure storage (same
/// mechanism as the app lock and store key), the conversations and their model
/// choice in the encrypted device records, the settings in preferences.
/// Nothing here talks to a homeserver. Failures are logged without any value;
/// writes report success or failure to the caller; a conversation that cannot
/// be read or written throws [RecordsUnavailableException].
class AgentStore extends ChangeNotifier {
  AgentStore({FlutterSecureStorage? secure, DeviceRecords? records})
    : _secure = secure ?? openSecureStorage(),
      _givenRecords = records;

  final DeviceRecords? _givenRecords;
  DeviceRecords get records => _givenRecords ?? DeviceRecords.instance;

  /// Replaced by tests; production uses the real store.
  static AgentStore instance = AgentStore();

  static const _historyName = 'agent_history_v1';
  static const providerPref = 'agent_provider_v1';
  static const modelPref = 'agent_model_v1';
  static const effortPref = 'agent_effort_v1';
  static const maxTokensPref = 'agent_max_tokens_v1';
  static const customBasePref = 'agent_custom_base_v1';
  static const sessionPref = 'agent_session_v1';
  final FlutterSecureStorage _secure;

  /// The address the key of the user's own provider was saved for.
  static const _customKeyBase = 'agent_api_key_custom_base_v1';

  /// Key of one provider (REQ-MISC-035); anthropic is the pre-existing slot.
  /// The key of the user's own provider belongs to one address: it is given
  /// only for [customBase] equal to it.
  Future<String?> readKey([
    AgentProvider provider = AgentProvider.anthropic,
    String? customBase,
  ]) async {
    final key = await storedKey(provider);
    if (key == null || !provider.isCustom) return key;
    final base = normalizeCustomBase(customBase ?? '');
    try {
      return base != null && base == await _boundBase() ? key : null;
    } catch (e) {
      AgentLog.error('store', 'read_key_failed', cause: e);
      return null;
    }
  }

  /// The address of the custom key. A key saved without one, as earlier builds
  /// did, takes the saved default address.
  Future<String?> _boundBase() async {
    final bound = await _secure.read(key: _customKeyBase);
    if (bound != null) return bound;
    final p = await SharedPreferences.getInstance();
    final base = normalizeCustomBase(p.getString(customBasePref) ?? '');
    if (base == null) return null;
    await _secure.write(key: _customKeyBase, value: base);
    return base;
  }

  /// The stored key of [provider] whatever it may be sent to: for showing that
  /// there is one, never for a request.
  Future<String?> storedKey([
    AgentProvider provider = AgentProvider.anthropic,
  ]) async {
    try {
      final k = await _secure.read(key: provider.keyName);
      return (k == null || k.isEmpty) ? null : k;
    } catch (e) {
      AgentLog.error('store', 'read_key_failed', cause: e);
      return null;
    }
  }

  Future<bool> hasKey([AgentProvider provider = AgentProvider.anthropic]) async =>
      (await storedKey(provider)) != null;

  /// purpose: Write the API key of one provider and prove it was stored.
  /// input: key (trimmed before writing); provider; customBase - the address
  /// the key of the user's own provider is for.
  /// output: bool - true only when the key read back equals the one written; false on a thrown write or a write that silently stored nothing.
  /// sideEffects: writes secure storage; notifies listeners. The key is never logged.
  Future<bool> saveKey(
    String key, [
    AgentProvider provider = AgentProvider.anthropic,
    String? customBase,
  ]) async {
    final v = key.trim();
    var ok = false;
    try {
      // The old address goes first: a new key is never left beside it.
      if (provider.isCustom) await _secure.delete(key: _customKeyBase);
      await _secure.write(key: provider.keyName, value: v);
      ok = (await _secure.read(key: provider.keyName)) == v;
      final base = normalizeCustomBase(customBase ?? '');
      if (ok && provider.isCustom && base != null) {
        await _secure.write(key: _customKeyBase, value: base);
        ok = (await _secure.read(key: _customKeyBase)) == base;
      }
    } catch (e) {
      AgentLog.error('store', 'save_key_failed', cause: e);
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
      if (provider.isCustom) await _secure.delete(key: _customKeyBase);
    } catch (e) {
      AgentLog.error('store', 'remove_key_failed', cause: e);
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
      AgentLog.error('store', 'load_selection_failed', cause: e);
      return const AgentSelection(null, null, null);
    }
  }

  Future<AgentEffort> loadEffort() async {
    try {
      final p = await SharedPreferences.getInstance();
      return effortByName(p.getString(effortPref));
    } catch (e) {
      AgentLog.error('store', 'load_effort_failed', cause: e);
      return AgentEffort.auto;
    }
  }

  /// The reply limit the user set, [AgentClient.defaultMaxTokens] when none is
  /// set. A stored value that is not a whole number in range is not used and is
  /// logged: what is not clearly a setting is the default.
  Future<int> loadMaxTokens() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.get(maxTokensPref);
      if (raw == null) return AgentClient.defaultMaxTokens;
      if (raw is int && validMaxTokens(raw)) return raw;
      AgentLog.warn('store', 'max_tokens_unusable', {'type': raw.runtimeType});
      return AgentClient.defaultMaxTokens;
    } catch (e) {
      AgentLog.error('store', 'load_max_tokens_failed', cause: e);
      return AgentClient.defaultMaxTokens;
    }
  }

  /// False when [n] is out of range or it could not be stored.
  Future<bool> saveMaxTokens(int n) async {
    if (!validMaxTokens(n)) {
      AgentLog.warn('store', 'max_tokens_refused', {'value': n});
      return false;
    }
    var ok = false;
    try {
      final p = await SharedPreferences.getInstance();
      ok = await p.setInt(maxTokensPref, n);
    } catch (e) {
      AgentLog.error('store', 'save_max_tokens_failed', cause: e);
    }
    notifyListeners();
    return ok;
  }

  static bool validMaxTokens(int n) =>
      n >= AgentClient.minMaxTokens && n <= AgentClient.maxMaxTokens;

  /// The limit typed in the settings, or null when it is not a whole number in
  /// range.
  static int? parseMaxTokens(String text) {
    final n = int.tryParse(text.trim());
    return n != null && validMaxTokens(n) ? n : null;
  }

  Future<bool> saveEffort(AgentEffort effort) async {
    var ok = false;
    try {
      final p = await SharedPreferences.getInstance();
      ok = await p.setString(effortPref, effort.name);
    } catch (e) {
      AgentLog.error('store', 'save_effort_failed', cause: e);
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
      // A key without an address takes the one that is being replaced.
      if (await storedKey(AgentProvider.custom) != null) await _boundBase();
      ok = await p.setString(providerPref, provider.id);
      ok = _clean(model) == null
          ? await p.remove(modelPref) && ok
          : await p.setString(modelPref, _clean(model)!) && ok;
      ok = _clean(customBase) == null
          ? await p.remove(customBasePref) && ok
          : await p.setString(customBasePref, _clean(customBase)!) && ok;
    } catch (e) {
      AgentLog.error('store', 'save_selection_failed', cause: e);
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
      final raw = await _locked(() async {
        await _move();
        return (await records.list(_selectionKind))[sessionId];
      });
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
      AgentLog.error('store', 'load_chat_selection_failed', cause: e);
    }
    return loadSelection();
  }

  /// purpose: Remember the provider/model chosen in one conversation.
  /// input: sessionId; provider; model; customBase.
  /// output: bool - false when the write failed.
  /// sideEffects: writes the device records; notifies listeners.
  Future<bool> saveChatSelection(
    String sessionId,
    AgentProvider provider,
    String? model,
    String? customBase,
  ) async {
    var ok = false;
    try {
      await _locked(() async {
        await _move();
        await records.apply([
          RecordOp.put(
            _selectionKind,
            sessionId,
            jsonEncode({
              'provider': provider.id,
              'model': _clean(model),
              'customBase': _clean(customBase),
            }),
          ),
        ]);
      });
      ok = true;
    } catch (e) {
      AgentLog.error('store', 'save_chat_selection_failed', cause: e);
    }
    notifyListeners();
    return ok;
  }

  // ── Conversations ───────────────────────────────────────────────────────
  //
  // Each conversation is a chat-list row of its own: one record of `agent_chat`
  // lists it, each of its messages is a record of `agent_msg.<id>`. A record
  // that cannot be read is copied aside before anything is written over it.

  static const _chatKind = 'agent_chat';
  static const _selectionKind = 'agent_selection';
  static String _messageKind(String id) => 'agent_msg.$id';
  static String _messageId(int i) => i.toString().padLeft(6, '0');

  /// Preference keys of the builds that kept all of this in preferences.
  static const _chatsName = 'agent_chats_v1';
  static const _historyPrefix = '$_historyName.';

  /// Suffix of the key those builds copied a damaged value to.
  static const unreadableSuffix = '.unreadable';

  // Per store, not per process: the app has one store ([instance]), and a
  // chain shared by every instance would let a call that never finishes (a
  // test that ended with one pending) hold all the others for good.
  Future<void> _chain = Future.value();

  /// Runs [body] after every earlier call: a read-modify-write must not
  /// interleave with another one.
  Future<T> _locked<T>(Future<T> Function() body) {
    final done = _chain.then((_) => body());
    _chain = done.then((_) {}, onError: (_) {});
    return done;
  }

  /// Core CSPRNG source (set by the backend). REQ-E2EE-014 thin shell.
  static String Function(int n)? randomB64Source;

  /// A fresh 128-bit id as 32 hex chars: a conversation id, or the session id
  /// the provider sees (OpenCode Go's `x-opencode-session`, prompt-cache keys).
  /// Randomness comes from the core CSPRNG (REQ-E2EE-014, thin shell).
  static String newId({String Function(int n)? randomB64}) =>
      _newSessionId(randomB64: randomB64 ?? randomB64Source);

  /// Where the key of the records is lost: go on with empty ones, the old ones
  /// kept aside ([DeviceRecords.startOver]).
  Future<void> startOver() async {
    await records.startOver();
    notifyListeners();
  }

  /// The conversations, most recently active first.
  Future<List<AgentConversation>> loadConversations() => _locked(() async {
    await _move();
    final list = (await _index()).values.toList();
    return list..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  });

  Future<AgentConversation?> conversation(String id) async {
    for (final c in await loadConversations()) {
      if (c.id == id) return c;
    }
    return null;
  }

  Future<List<AgentMessage>> loadConversationHistory(String id) =>
      _locked(() async {
        await _move();
        return _withLiveTexts(id, await _messages(id));
      });

  Future<Map<String, AgentConversation>> _index() async {
    final out = <String, AgentConversation>{};
    for (final row in (await records.list(_chatKind)).entries) {
      Object? json;
      try {
        json = jsonDecode(row.value);
      } on FormatException {
        json = null;
      }
      final c = json == null ? null : AgentConversation.fromJson(json);
      if (c == null) {
        await _keepAside('$_chatKind/${row.key}', row.value);
      } else {
        out[row.key] = c;
      }
    }
    return out;
  }

  Future<List<AgentMessage>> _messages(String id) async {
    final out = <AgentMessage>[];
    for (final row in (await records.list(_messageKind(id))).entries) {
      try {
        out.add(
          AgentMessage.fromJson(
            Map<String, dynamic>.from(jsonDecode(row.value) as Map),
          ),
        );
      } catch (_) {
        await _keepAside('${_messageKind(id)}/${row.key}', row.value);
      }
    }
    return out;
  }

  Future<void> _keepAside(String name, String raw) async {
    AgentLog.warn('store', 'unreadable_kept_aside', {'chars': raw.length});
    await records.apply([
      RecordOp.put(DeviceRecords.unreadableKind, name, raw),
    ]);
  }

  // START_AGENT_STORE_MOVE
  /// purpose: move what earlier builds kept in preferences into the records:
  ///   the single conversation, the index, the histories, the copies kept aside
  ///   and the per-conversation model choice.
  /// sideEffects: see [DeviceRecords.movePrefs]. A value that cannot be read is
  ///   kept whole under [DeviceRecords.unreadableKind].
  Future<void> _move() async {
    final p = await SharedPreferences.getInstance();
    bool ours(String k) =>
        k == _chatsName ||
        k == '$_chatsName$unreadableSuffix' ||
        k == _historyName ||
        k == sessionPref ||
        k.startsWith(_historyPrefix) ||
        k.startsWith(chatSelectionPrefix) ||
        k.startsWith('$_historyName$unreadableSuffix');
    final keys = p.getKeys().where(ours).toList()..sort();
    if (keys.isEmpty) return;
    await records.movePrefs(p, 'agent', keys, () => _moveOps(p, keys));
  }

  static List<List<String>> _moveOps(SharedPreferences p, List<String> keys) {
    final ops = <List<String>>[];
    void aside(String key, String raw) => ops.add(
      RecordOp.put(
        DeviceRecords.unreadableKind,
        key,
        _withoutHubTexts(raw) ?? raw,
      ),
    );

    /// Readable messages of the list under [key].
    List<AgentMessage> history(String key) {
      final raw = p.getString(key);
      if (raw == null) return const [];
      final out = <AgentMessage>[];
      var damaged = false;
      try {
        // Records of before the hub steps were marked are marked here, so
        // that the write below leaves their texts out.
        for (final j in jsonDecode(_withoutHubTexts(raw) ?? raw) as List) {
          try {
            out.add(AgentMessage.fromJson(Map<String, dynamic>.from(j as Map)));
          } catch (_) {
            damaged = true;
          }
        }
      } catch (_) {
        damaged = true;
      }
      if (damaged) aside(key, raw);
      return out;
    }

    void messages(String id, List<AgentMessage> list) {
      for (final (i, m) in list.indexed) {
        ops.add(
          RecordOp.put(_messageKind(id), _messageId(i), jsonEncode(m.toJson())),
        );
      }
    }

    void row(AgentConversation c) =>
        ops.add(RecordOp.put(_chatKind, c.id, jsonEncode(c.toJson())));

    AgentConversation rebuilt(String id, List<AgentMessage> m, int at) =>
        AgentConversation(
          id: id,
          session: id,
          title: AgentConversation.titleOf(m),
          preview: AgentConversation.previewOf(m),
          updatedAt: at,
        );

    final now = DateTime.now().millisecondsSinceEpoch;
    final named = <String>{};
    var indexDamaged = false;
    final index = p.getString(_chatsName);
    if (index != null) {
      try {
        for (final j in jsonDecode(index) as List) {
          final c = AgentConversation.fromJson(j);
          if (c == null) {
            indexDamaged = true;
          } else {
            named.add(c.id);
            row(c);
          }
        }
      } catch (_) {
        indexDamaged = true;
      }
      if (indexDamaged) aside(_chatsName, index);
    }

    var n = 0;
    for (final key in keys) {
      if (key.endsWith(unreadableSuffix)) {
        final raw = p.getString(key);
        if (raw != null) aside(key, raw);
      } else if (key.startsWith(_historyPrefix)) {
        final id = key.substring(_historyPrefix.length);
        final list = history(key);
        messages(id, list);
        // The messages are there: a damaged index gets its row back.
        if (indexDamaged && !named.contains(id) && list.isNotEmpty) {
          row(rebuilt(id, list, now - n++));
        }
      } else if (key.startsWith(chatSelectionPrefix)) {
        final raw = p.getString(key);
        final session = key.substring(chatSelectionPrefix.length);
        if (raw != null) ops.add(RecordOp.put(_selectionKind, session, raw));
      }
    }

    // The earlier versions kept one conversation: `agent_history_v1` and the
    // session id `agent_session_v1`. It becomes the first row, keeping its
    // session id so its model choice (keyed by session) stays with it. With an
    // index present it is a left-over copy of a conversation that is in it.
    if (index == null) {
      final list = history(_historyName);
      if (list.isNotEmpty) {
        final session = p.getString(sessionPref);
        final id = (session != null && session.isNotEmpty) ? session : newId();
        messages(id, list);
        row(rebuilt(id, list, now));
      }
    }
    return ops;
  }

  // END_AGENT_STORE_MOVE

  // START_AGENT_STORE_HUB_STEPS
  // purpose: the device keeps no copy of the hub. Writing omits the text of hub
  //   steps (AgentMessage.toJson), the move of old values writes through it, and
  //   the running app holds the texts in memory so that they stay readable until
  //   it is closed.

  static final _liveTexts = <String, Map<int, AgentMessage>>{};

  /// What a restart of the app forgets.
  @visibleForTesting
  static void forgetLiveTexts() => _liveTexts.clear();

  void _keepLiveTexts(String id, List<AgentMessage> history) {
    _liveTexts[id] = {
      for (final (i, m) in history.indexed)
        if (m.source == AgentToolSource.hub && m.text.isNotEmpty) i: m,
    };
  }

  List<AgentMessage> _withLiveTexts(String id, List<AgentMessage> read) {
    final live = _liveTexts[id];
    if (live == null) return read;
    return [
      for (final (i, m) in read.indexed)
        if (live[i] case final kept?
            when m.source == AgentToolSource.hub &&
                m.toolName == kept.toolName &&
                m.objectId == kept.objectId)
          kept
        else
          m,
    ];
  }

  /// [raw] without the texts of hub steps, or null when it holds none. Works on
  /// the stored entries, so the ones that cannot be read stay as they are.
  static String? _withoutHubTexts(String raw) {
    final Object? list;
    try {
      list = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (list is! List) return null;
    var changed = false;
    for (final e in list) {
      if (e is! Map || e['role'] != 'tool') continue;
      final text = e['text'];
      if (text is! String || text.isEmpty) continue;
      final source = e['source'];
      if (source != AgentToolSource.hub.name &&
          (source != null || !recordedHubToolNames.contains(e['tool']))) {
        continue;
      }
      if (e['tool'] == HubToolNames.taskAdd) {
        final id = hubAnswerId(text);
        if (id != null) e['object'] = id;
      }
      e['source'] = AgentToolSource.hub.name;
      e['text'] = '';
      changed = true;
    }
    return changed ? jsonEncode(list) : null;
  }

  // END_AGENT_STORE_HUB_STEPS

  /// Writes the messages of conversation [id] and its row in the index, and
  /// creates the row when the conversation is new. Only the messages that
  /// changed are written. [session] is the id the provider sees. The title is
  /// the first thing the user said, kept once set. An empty [history] is a
  /// conversation with nothing in it: it is removed (Clear), never kept as a
  /// blank row. On return everything is on disk.
  Future<void> saveConversation(
    String id,
    String session,
    List<AgentMessage> history,
  ) async {
    if (history.isEmpty) return deleteConversation(id);
    await _locked(() async {
      await _move();
      final old = (await _index())[id];
      // Unreadable rows are copied aside before their places are written.
      await _messages(id);
      final kind = _messageKind(id);
      final stored = await records.list(kind);
      final ops = <List<String>>[];
      for (final (i, m) in history.indexed) {
        final value = jsonEncode(m.toJson());
        if (stored.remove(_messageId(i)) != value) {
          ops.add(RecordOp.put(kind, _messageId(i), value));
        }
      }
      ops.addAll([for (final gone in stored.keys) RecordOp.delete(kind, gone)]);
      final next = AgentConversation(
        id: id,
        session: session,
        title: old != null && old.title.isNotEmpty
            ? old.title
            : AgentConversation.titleOf(history),
        preview: AgentConversation.previewOf(history),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      ops.add(RecordOp.put(_chatKind, id, jsonEncode(next.toJson())));
      if (old != null && old.session != session) {
        ops.add(RecordOp.delete(_selectionKind, old.session));
      }
      _keepLiveTexts(id, history);
      await records.apply(ops);
      notifyListeners();
    });
  }

  /// Gives conversation [id] the name [title] (one line, cut to what a row
  /// shows). An empty [title] goes back to the first thing the user said. The
  /// name is kept as the conversation goes on. False when there is no such
  /// conversation.
  Future<bool> renameConversation(String id, String title) => _locked(() async {
    await _move();
    final c = (await _index())[id];
    if (c == null) return false;
    var name = oneLine(title, AgentConversation.titleMax);
    if (name.isEmpty) name = AgentConversation.titleOf(await _messages(id));
    if (name == c.title) return true;
    final renamed = AgentConversation(
      id: c.id,
      session: c.session,
      title: name,
      preview: c.preview,
      updatedAt: c.updatedAt,
    );
    await records.apply([
      RecordOp.put(_chatKind, id, jsonEncode(renamed.toJson())),
    ]);
    notifyListeners();
    return true;
  });

  /// Removes a conversation: its row, its messages and its model choice.
  Future<void> deleteConversation(String id) => _locked(() async {
    await _move();
    final c = (await _index())[id];
    if (c == null) return;
    await records.apply([
      RecordOp.delete(_chatKind, id),
      RecordOp.clear(_messageKind(id)),
      RecordOp.delete(_selectionKind, c.session),
    ]);
    _liveTexts.remove(id);
    notifyListeners();
  });

  static String _newSessionId({String Function(int n)? randomB64}) {
    // REQ-E2EE-014 / REQ-ARCH-001: randomness from the core CSPRNG, not Dart.
    // `randomB64` is the core generator (RustSdkBackend.randomBytesBase64);
    // without it we fall back to a local CSPRNG only for isolated unit tests
    // that never touch the core.
    final b64 = randomB64?.call(16);
    if (b64 != null && b64.isNotEmpty) {
      final bytes = base64.decode(b64);
      return [for (final b in bytes.take(16)) b.toRadixString(16).padLeft(2, '0')].join();
    }
    // Test-only fallback (no core handle). Production always passes randomB64.
    final bytes = Uint8List(16);
    final sw = Stopwatch()..start();
    // Deterministic-but-unpredictable-enough is not the goal here; tests just
    // need a fresh id. Production always passes randomB64.
    final seed = DateTime.now().microsecondsSinceEpoch ^ sw.elapsedMicroseconds;
    var x = seed;
    for (var i = 0; i < bytes.length; i++) {
      x ^= (x << 13);
      x ^= (x >> 7);
      x ^= (x << 17);
      bytes[i] = (x & 0xff);
    }
    return [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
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

/// One conversation of the agent: a row in the chat list.
class AgentConversation {
  /// Stable: the key of its messages, its row, how a tool names it.
  final String id;

  /// What the provider sees as the conversation id; Clear starts a new one.
  final String session;

  /// The first thing the user said, until there is something.
  final String title;

  /// The end of the last message, for the row.
  final String preview;

  /// Milliseconds since the epoch of the last write.
  final int updatedAt;
  const AgentConversation({
    required this.id,
    required this.session,
    this.title = '',
    this.preview = '',
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'session': session,
    'title': title,
    'preview': preview,
    'updated': updatedAt,
  };

  static AgentConversation? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'];
    final session = j['session'];
    if (id is! String || id.isEmpty || session is! String || session.isEmpty) {
      return null;
    }
    return AgentConversation(
      id: id,
      session: session,
      title: j['title'] is String ? j['title'] as String : '',
      preview: j['preview'] is String ? j['preview'] as String : '',
      updatedAt: (j['updated'] as num?)?.toInt() ?? 0,
    );
  }

  /// The longest name a row shows.
  static const titleMax = 40;
  static const _previewMax = 80;

  /// The first user message, on one line.
  static String titleOf(List<AgentMessage> h) {
    for (final m in h) {
      if (m.role == 'user' && m.text.trim().isNotEmpty) {
        return oneLine(m.text, titleMax);
      }
    }
    return '';
  }

  /// The last thing said (not a tool step), on one line.
  static String previewOf(List<AgentMessage> h) {
    for (final m in h.reversed) {
      if (m.role != 'tool' && !m.isError && m.text.trim().isNotEmpty) {
        return oneLine(m.text, _previewMax);
      }
    }
    return '';
  }
}
