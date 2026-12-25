// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The app's chats as the agent's tools read them: the joined Matrix rooms
// (through the backend) and the user's conversations with the agent (through
// the agent store). The tools themselves know neither; see room_tools.dart.
import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/domain/room_access.dart';
import 'package:barechat/barechat/agent/domain/room_tools.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart' show applyEdits;

/// What the user's own messages and the agent's are called in a conversation
/// with the agent when the agent reads it.
const agentChatUser = 'me';
const agentChatAgent = 'agent';

class AgentChatSources {
  AgentChatSources({required this.store, required this.currentConversation})
    : _session = BareChatBackend().session;

  /// The account the tools were offered under: after it is left they see none.
  final int _session;

  final AgentStore store;

  /// The conversation the tools run in; marked in the list.
  final String currentConversation;

  BareChatBackend get _backend => BareChatBackend();

  /// Whether a Matrix account is signed in. The agent works without one: its
  /// own conversations, reminders and the time need no account. Rooms, their
  /// messages and sending into them do, so without one there are none to list,
  /// read or search, and the tools say so instead of returning what the
  /// previous session left in the room store.
  bool get signedIn => _backend.session == _session && _backend.isLoggedIn;

  BCRoom? _joined(String id) {
    if (!signedIn) return null;
    for (final r in _backend.rooms) {
      if (r.id == id && r.membership == BCMembership.join) return r;
    }
    return null;
  }

  /// The joined rooms: none without a signed-in account. Throws when the chat
  /// list is not there.
  List<RoomEntry> rooms() {
    if (!signedIn) return const [];
    final me = _backend.userId;
    final out = <RoomEntry>[];
    for (final r in _backend.rooms) {
      if (r.membership != BCMembership.join) continue;
      final e = r.latestEvent;
      final last = e == null ? null : chatLineOf(e, myId: me);
      out.add(
        RoomEntry(
          r.id,
          r.displayName,
          isDirect: r.isDirectChat,
          // What the chat list counts: the notifications, and a chat the user
          // marked unread by hand counts as one.
          unread: r.notificationCount > 0
              ? r.notificationCount
              : (r.isMarkedUnread ? 1 : 0),
          activity: r.sortTime,
          lastText: last?.text,
          lastSender: last?.sender,
        ),
      );
    }
    return out;
  }

  /// The user's conversations with the agent. Throws when they cannot be read.
  Future<List<RoomEntry>> agentChats() async => [
    for (final c in await store.loadConversations())
      RoomEntry(
        AgentRoomAccess.agentChatId(c.id),
        c.title.isEmpty ? 'AI agent' : c.title,
        isAgentChat: true,
        isCurrent: c.id == currentConversation,
        activity: c.updatedAt,
        lastText: c.preview,
      ),
  ];

  /// The name of a chat, or null when there is no such chat.
  Future<String?> roomName(String id) async {
    if (AgentRoomAccess.isAgentChat(id)) {
      final c = await store.conversation(AgentRoomAccess.conversationOf(id));
      if (c == null) return null;
      return c.title.isEmpty ? 'AI agent' : c.title;
    }
    return _joined(id)?.displayName;
  }

  Future<RoomPage> readPage(
    String roomId, {
    String? before,
    required int limit,
  }) async {
    if (AgentRoomAccess.isAgentChat(roomId)) {
      return _agentPage(roomId, before, limit);
    }
    final res = await _backend.getMessages(roomId, from: before, limit: limit);
    final me = _backend.userId;
    // Newest first, as the chat shows them; the edits are folded into the
    // messages they replace.
    final events = applyEdits(res.events, myUserId: me);
    final lines = <ChatLine>[
      for (final e in events.reversed) ?chatLineOf(e, myId: me),
    ];
    return RoomPage(lines, older: res.end.isEmpty ? null : res.end);
  }

  /// A conversation with the agent: its says and answers, without the tool
  /// steps and the errors. [before] is the index the page ends at.
  Future<RoomPage> _agentPage(String roomId, String? before, int limit) async {
    final id = AgentRoomAccess.conversationOf(roomId);
    final said = <AgentMessage>[
      for (final m in await store.loadConversationHistory(id))
        if ((m.role == 'user' || m.role == 'assistant') &&
            !m.isError &&
            m.text.trim().isNotEmpty)
          m,
    ];
    final end = (int.tryParse(before ?? '') ?? said.length).clamp(
      0,
      said.length,
    );
    final start = (end - limit).clamp(0, end);
    return RoomPage([
      for (var i = start; i < end; i++)
        ChatLine(
          'm$i',
          said[i].role == 'user' ? agentChatUser : agentChatAgent,
          0,
          said[i].text,
        ),
    ], older: start > 0 ? '$start' : null);
  }

  Future<List<BCSearchResult>> search(String query, Set<String> rooms) =>
      _backend.searchMessages(query, rooms: rooms);
}
