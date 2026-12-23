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
  static const maxTokensPref = 'agent_max_tokens_v1';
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
      AgentLog.error('store', 'read_key_failed', cause: e);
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
      AgentLog.error('store', 'load_chat_selection_failed', cause: e);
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
      AgentLog.error('store', 'save_chat_selection_failed', cause: e);
    }
    notifyListeners();
    return ok;
  }

  // ── Conversations ───────────────────────────────────────────────────────
  //
  // Each conversation is a chat-list row of its own: the index (`agent_chats_v1`)
  // lists them, the messages of one live under `agent_history_v1.<id>`. A value
  // that cannot be read is copied to `<key>.unreadable` before anything is
  // written over it, so a damaged value never costs the user the rest nor the
  // damaged text itself.

  static const _chatsName = 'agent_chats_v1';
  static const _historyPrefix = '$_historyName.';

  /// Suffix of the key a damaged value is copied to.
  static const unreadableSuffix = '.unreadable';

  // Per store, not per process: the app has one store ([instance]), and a
  // chain shared by every instance would let a call that never finishes (a
  // test that ended with one pending) hold all the others for good.
  Future<void> _chain = Future.value();

  /// Runs [body] after every earlier call: a read-modify-write of the index
  /// must not interleave with another one.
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

  /// The conversations, most recently active first. The first call after an
  /// update moves the single conversation of the earlier versions
  /// (`agent_history_v1` + `agent_session_v1`) into the index.
  Future<List<AgentConversation>> loadConversations() =>
      _locked(_loadConversations);

  Future<List<AgentConversation>> _loadConversations() async {
    final p = await SharedPreferences.getInstance();
    await _dropStoredHubTexts(p);
    final raw = p.getString(_chatsName);
    final list = raw == null
        ? await _migrateSingleChat(p)
        : await _readIndex(p, raw);
    if (raw != null) {
      // Left over from before the index: a copy of a conversation that is in it.
      if (p.containsKey(_historyName)) await p.remove(_historyName);
      if (p.containsKey(sessionPref)) await p.remove(sessionPref);
    }
    return [...list]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  Future<AgentConversation?> conversation(String id) async {
    for (final c in await loadConversations()) {
      if (c.id == id) return c;
    }
    return null;
  }

  Future<List<AgentMessage>> loadConversationHistory(String id) =>
      _locked(() async {
        final p = await SharedPreferences.getInstance();
        await _dropStoredHubTexts(p);
        final key = '$_historyPrefix$id';
        return _withLiveTexts(key, await _readHistory(p, key));
      });

  // START_AGENT_STORE_HUB_STEPS
  // purpose: the device keeps no copy of the hub. Writing omits the text of hub
  //   steps (AgentMessage.toJson); records written before are rewritten without
  //   it; the running app holds the texts in memory so that they stay readable
  //   until it is closed.

  static final _liveTexts = <String, Map<int, AgentMessage>>{};
  static SharedPreferences? _cleaned;

  /// What a restart of the app forgets.
  @visibleForTesting
  static void forgetLiveTexts() {
    _liveTexts.clear();
    _cleaned = null;
  }

  void _keepLiveTexts(String key, List<AgentMessage> history) {
    _liveTexts[key] = {
      for (final (i, m) in history.indexed)
        if (m.source == AgentToolSource.hub && m.text.isNotEmpty) i: m,
    };
  }

  List<AgentMessage> _withLiveTexts(String key, List<AgentMessage> read) {
    final live = _liveTexts[key];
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

  /// Once per run: every stored conversation, the single one of the earlier
  /// versions and the copies kept aside. A value that is not a list of entries
  /// is left as it is: it is the only copy of that conversation.
  Future<void> _dropStoredHubTexts(SharedPreferences p) async {
    if (identical(p, _cleaned)) return;
    for (final key in p.getKeys().toList()) {
      if (!key.startsWith(_historyName)) continue;
      final raw = p.getString(key);
      if (raw == null) continue;
      final clean = _withoutHubTexts(raw);
      if (clean != null) await p.setString(key, clean);
    }
    _cleaned = p;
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
  /// creates the row when the conversation is new. [session] is the id the
  /// provider sees. The title is the first thing the user said, kept once set.
  /// An empty [history] is a conversation with nothing in it: it is removed
  /// (Clear), never kept as a blank row.
  Future<void> saveConversation(
    String id,
    String session,
    List<AgentMessage> history,
  ) async {
    if (history.isEmpty) return deleteConversation(id);
    await _locked(() async {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_chatsName);
      final index = [
        ...(raw == null
            ? await _migrateSingleChat(p)
            : await _readIndex(p, raw)),
      ];
      final at = index.indexWhere((c) => c.id == id);
      _keepLiveTexts('$_historyPrefix$id', history);
      await p.setString(
        '$_historyPrefix$id',
        jsonEncode([for (final m in history) m.toJson()]),
      );
      final old = at < 0 ? null : index[at];
      final next = AgentConversation(
        id: id,
        session: session,
        title: old != null && old.title.isNotEmpty
            ? old.title
            : AgentConversation.titleOf(history),
        preview: AgentConversation.previewOf(history),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      if (at < 0) {
        index.add(next);
      } else {
        index[at] = next;
      }
      await _writeIndex(p, index);
      if (old != null && old.session != session) {
        await p.remove('$chatSelectionPrefix${old.session}');
      }
      notifyListeners();
    });
  }

  /// Gives conversation [id] the name [title] (one line, cut to what a row
  /// shows). An empty [title] goes back to the first thing the user said. The
  /// name is kept as the conversation goes on. False when there is no such
  /// conversation.
  Future<bool> renameConversation(String id, String title) => _locked(() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_chatsName);
    if (raw == null) return false;
    final index = [...await _readIndex(p, raw)];
    final at = index.indexWhere((c) => c.id == id);
    if (at < 0) return false;
    final c = index[at];
    var name = oneLine(title, AgentConversation.titleMax);
    if (name.isEmpty) {
      name = AgentConversation.titleOf(await _readHistory(p, '$_historyPrefix$id'));
    }
    if (name == c.title) return true;
    index[at] = AgentConversation(
      id: c.id,
      session: c.session,
      title: name,
      preview: c.preview,
      updatedAt: c.updatedAt,
    );
    await _writeIndex(p, index);
    notifyListeners();
    return true;
  });

  /// Removes a conversation: its row, its messages and its model choice.
  Future<void> deleteConversation(String id) => _locked(() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_chatsName);
    if (raw == null) return;
    final index = await _readIndex(p, raw);
    final gone = index.where((c) => c.id == id).toList();
    if (gone.isEmpty) return;
    await _writeIndex(p, [
      for (final c in index)
        if (c.id != id) c,
    ]);
    await p.remove('$_historyPrefix$id');
    _liveTexts.remove('$_historyPrefix$id');
    for (final c in gone) {
      await p.remove('$chatSelectionPrefix${c.session}');
    }
    notifyListeners();
  });

  Future<void> _writeIndex(SharedPreferences p, List<AgentConversation> list) =>
      p.setString(_chatsName, jsonEncode([for (final c in list) c.toJson()]));

  /// Copies a value that cannot be read aside, once per distinct text.
  Future<void> _keepUnreadable(
    SharedPreferences p,
    String key,
    String raw,
  ) async {
    AgentLog.warn('store', 'unreadable_kept_aside', {
      'key': key,
      'kept_as': '$key$unreadableSuffix',
      'chars': raw.length,
    });
    await p.setString('$key$unreadableSuffix', raw);
  }

  /// The messages stored under [key]; an entry that cannot be read is dropped
  /// from the list after the stored text is kept aside.
  Future<List<AgentMessage>> _readHistory(
    SharedPreferences p,
    String key,
  ) async {
    final raw = p.getString(key);
    if (raw == null) return [];
    return _parseHistory(p, key, raw);
  }

  Future<List<AgentMessage>> _parseHistory(
    SharedPreferences p,
    String key,
    String raw,
  ) async {
    final out = <AgentMessage>[];
    var damaged = false;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) throw const FormatException('not a list');
      for (final j in decoded) {
        try {
          out.add(AgentMessage.fromJson(Map<String, dynamic>.from(j as Map)));
        } catch (_) {
          damaged = true;
        }
      }
    } catch (_) {
      damaged = true;
    }
    if (damaged) await _keepUnreadable(p, key, raw);
    return out;
  }

  Future<List<AgentConversation>> _readIndex(
    SharedPreferences p,
    String raw,
  ) async {
    final out = <AgentConversation>[];
    var damaged = false;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) throw const FormatException('not a list');
      for (final j in decoded) {
        final c = AgentConversation.fromJson(j);
        if (c == null) {
          damaged = true;
        } else {
          out.add(c);
        }
      }
    } catch (_) {
      damaged = true;
    }
    if (!damaged) return out;
    await _keepUnreadable(p, _chatsName, raw);
    // The messages are still there: bring back a row for each conversation the
    // index no longer names.
    final known = {for (final c in out) c.id};
    var n = 0;
    for (final key in p.getKeys().toList()..sort()) {
      if (!key.startsWith(_historyPrefix) || key.endsWith(unreadableSuffix)) {
        continue;
      }
      final id = key.substring(_historyPrefix.length);
      if (known.contains(id)) continue;
      final messages = await _readHistory(p, key);
      if (messages.isEmpty) continue;
      out.add(
        AgentConversation(
          id: id,
          session: id,
          title: AgentConversation.titleOf(messages),
          preview: AgentConversation.previewOf(messages),
          updatedAt: DateTime.now().millisecondsSinceEpoch - n++,
        ),
      );
    }
    await _writeIndex(p, out);
    return out;
  }

  /// The earlier versions kept one conversation: `agent_history_v1` and the
  /// session id `agent_session_v1`. It becomes the first row, keeping its
  /// session id so its model choice (keyed by session) stays with it.
  Future<List<AgentConversation>> _migrateSingleChat(
    SharedPreferences p,
  ) async {
    final rawHistory = p.getString(_historyName);
    final session = p.getString(sessionPref);
    if (rawHistory == null) return [];
    final messages = await _parseHistory(p, _historyName, rawHistory);
    if (messages.isEmpty) return [];
    final id = (session != null && session.isNotEmpty) ? session : newId();
    await p.setString(
      '$_historyPrefix$id',
      jsonEncode([for (final m in messages) m.toJson()]),
    );
    final list = [
      AgentConversation(
        id: id,
        session: id,
        title: AgentConversation.titleOf(messages),
        preview: AgentConversation.previewOf(messages),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    ];
    await _writeIndex(p, list);
    await p.remove(_historyName);
    await p.remove(sessionPref);
    return list;
  }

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
