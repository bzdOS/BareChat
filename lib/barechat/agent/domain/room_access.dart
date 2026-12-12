// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Which chats the agent may read.
//
// What the agent reads goes to the model's provider, so the user decides per
// chat: a Matrix room is closed until the user said yes to the agent's request
// for that room, and can take the yes back. The user's own conversations with
// the agent are always open to it (the user asked for that: the agent sees its
// own chats, this one included).
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class AgentRoomAccess {
  AgentRoomAccess();

  /// The one the app uses; the settings page and the tools share it.
  static final AgentRoomAccess instance = AgentRoomAccess();

  static const _name = 'agent_room_access_v1';

  /// Where the stored text is copied when part of it cannot be read.
  static const unreadableName = 'agent_room_access_v1.unreadable';

  /// The id of one of the user's conversations with the agent, as the agent's
  /// tools name it: `agent:<conversation id>`. A Matrix room id starts with
  /// `!`, so the two never meet.
  static const agentChatPrefix = 'agent:';

  static bool isAgentChat(String id) => id.startsWith(agentChatPrefix);
  static String agentChatId(String conversationId) =>
      '$agentChatPrefix$conversationId';
  static String conversationOf(String agentChatId) =>
      agentChatId.substring(agentChatPrefix.length);

  // Per instance: a read-modify-write of the stored list must not interleave
  // with another one.
  Future<void> _chain = Future.value();
  Future<T> _locked<T>(Future<T> Function() body) {
    final done = _chain.then((_) => body());
    _chain = done.then((_) {}, onError: (_) {});
    return done;
  }

  /// The Matrix rooms the user allowed. A value that cannot be read allows
  /// nothing (what is not clearly a yes is a no) and is first copied to
  /// [unreadableName], so it is never lost.
  Future<Set<String>> allowed() => _locked(_load);

  Future<Set<String>> _load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_name);
    if (raw == null) return {};
    final ids = <String>{};
    var damaged = false;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      damaged = true;
    }
    if (decoded is List) {
      for (final v in decoded) {
        if (v is String && v.isNotEmpty && !isAgentChat(v)) {
          ids.add(v);
        } else {
          damaged = true;
        }
      }
    } else {
      damaged = true;
    }
    if (damaged) {
      AgentLog.warn('AgentRoomAccess', 'part_of_the_stored_list_is_unreadable');
      await p.setString(unreadableName, raw);
      await _write(p, ids);
    }
    return ids;
  }

  Future<void> _write(SharedPreferences p, Set<String> ids) =>
      p.setString(_name, jsonEncode(ids.toList()..sort()));

  /// True when the agent may read [roomId] without asking.
  Future<bool> allows(String roomId) async =>
      isAgentChat(roomId) || (await allowed()).contains(roomId);

  Future<void> allow(String roomId) => _locked(() async {
    if (roomId.isEmpty || isAgentChat(roomId)) return;
    final p = await SharedPreferences.getInstance();
    final ids = await _load();
    if (ids.add(roomId)) await _write(p, ids);
  });

  /// True when [roomId] was allowed and is not any more.
  Future<bool> revoke(String roomId) => _locked(() async {
    final p = await SharedPreferences.getInstance();
    final ids = await _load();
    if (!ids.remove(roomId)) return false;
    await _write(p, ids);
    return true;
  });
}
