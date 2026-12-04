// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// A tool call failed in a way the model should hear about (bad arguments,
/// unknown room). The message goes back to the model as an error result.
class ToolError implements Exception {
  final String message;
  const ToolError(this.message);
  @override
  String toString() => 'ToolError($message)';
}

/// What the user is asked to approve before an outward tool runs: the exact
/// room and the exact text that would be sent.
class ToolConfirmation {
  final String toolName;
  final String room;
  final String text;
  const ToolConfirmation(this.toolName, this.room, this.text);
}

/// A capability the model may call on the device.
abstract class AgentTool {
  String get name;
  String get description;

  /// JSON schema of the arguments.
  Map<String, dynamic> get inputSchema;

  /// True when the tool acts on the owner's behalf outside the device. Such a
  /// tool never runs without an explicit confirmation by the user.
  bool get outward => false;

  /// Only for outward tools: the exact request shown to the user. Throws
  /// [ToolError] when the arguments are unusable.
  ToolConfirmation confirmation(Map<String, dynamic> args) =>
      throw UnsupportedError('local tool has no confirmation');

  /// Runs the tool and returns a short result for the model and the chat.
  Future<String> run(Map<String, dynamic> args);

  Map<String, dynamic> toApi() => {
    'name': name,
    'description': description,
    'input_schema': inputSchema,
  };

  /// OpenAI-compatible function-tool shape (REQ-MISC-035).
  Map<String, dynamic> toOpenAi() => {
    'type': 'function',
    'function': {
      'name': name,
      'description': description,
      'parameters': inputSchema,
    },
  };
}

class ToolRegistry {
  final Map<String, AgentTool> _tools;
  ToolRegistry(Iterable<AgentTool> tools)
    : _tools = {for (final t in tools) t.name: t};

  bool get isEmpty => _tools.isEmpty;
  AgentTool? byName(String name) => _tools[name];
  List<Map<String, dynamic>> toApi() => [
    for (final t in _tools.values) t.toApi(),
  ];
  List<Map<String, dynamic>> toOpenAi() => [
    for (final t in _tools.values) t.toOpenAi(),
  ];
}

class Reminder {
  final String title;
  final DateTime time;
  const Reminder(this.title, this.time);
  Map<String, dynamic> toJson() => {
    'title': title,
    'time': time.toUtc().toIso8601String(),
  };
}

/// App-local reminder storage (SharedPreferences). No OS notification is
/// scheduled in this slice.
class ReminderStore {
  static const _name = 'agent_reminders_v1';

  Future<List<Reminder>> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_name);
      if (raw == null) return [];
      return [
        for (final j in jsonDecode(raw) as List)
          Reminder(
            (j as Map)['title'] as String,
            DateTime.parse(j['time'] as String),
          ),
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> add(Reminder r) async {
    final all = [...await load(), r];
    final p = await SharedPreferences.getInstance();
    await p.setString(_name, jsonEncode([for (final x in all) x.toJson()]));
  }
}

class CreateReminderTool extends AgentTool {
  final ReminderStore store;
  CreateReminderTool(this.store);

  @override
  String get name => 'create_reminder';
  @override
  String get description =>
      'Store a reminder on this device. time is an ISO 8601 date-time.';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'title': {'type': 'string'},
      'time': {'type': 'string', 'description': 'ISO 8601 date-time'},
    },
    'required': ['title', 'time'],
  };

  @override
  Future<String> run(Map<String, dynamic> args) async {
    final title = (args['title'] as Object?)?.toString().trim() ?? '';
    final time = DateTime.tryParse((args['time'] as Object?)?.toString() ?? '');
    if (title.isEmpty) throw const ToolError('title is required');
    if (time == null) throw const ToolError('time must be ISO 8601');
    await store.add(Reminder(title, time));
    return 'Reminder saved: $title at ${time.toIso8601String()}';
  }
}

/// Sends a text into an existing room on the owner's behalf. Outward: only
/// runs after the user confirmed the exact room and text.
class SendMessageToContactTool extends AgentTool {
  /// Returns the display name of the room, or null when it does not exist.
  final String? Function(String roomId) roomName;
  final Future<void> Function(String roomId, String text) sender;
  SendMessageToContactTool({required this.roomName, required this.sender});

  @override
  String get name => 'send_message_to_contact';
  @override
  String get description =>
      'Send a text message into an existing chat room on behalf of the '
      'user. room_id must come from list_rooms: call list_rooms first to '
      'find it. The user must confirm before it is sent.';
  @override
  bool get outward => true;
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'room_id': {'type': 'string'},
      'text': {'type': 'string'},
    },
    'required': ['room_id', 'text'],
  };

  @override
  ToolConfirmation confirmation(Map<String, dynamic> args) {
    final id = (args['room_id'] as Object?)?.toString() ?? '';
    final text = (args['text'] as Object?)?.toString() ?? '';
    if (text.trim().isEmpty) throw const ToolError('text is required');
    final room = roomName(id);
    if (room == null) throw const ToolError('unknown room');
    return ToolConfirmation(name, room, text);
  }

  @override
  Future<String> run(Map<String, dynamic> args) async {
    final c = confirmation(args);
    await sender(args['room_id'] as String, c.text);
    return 'Message sent to ${c.room}';
  }
}

/// One joined room as the model may see it: id, name and direct-chat flag
/// only. Never message contents or members.
class RoomEntry {
  final String id;
  final String name;
  final bool isDirect;
  const RoomEntry(this.id, this.name, {this.isDirect = false});
}

/// Local, read-only: lists the rooms the user is joined to so the model can
/// find a room_id. Needs no confirmation.
class ListRoomsTool extends AgentTool {
  static const maxEntries = 50;
  final List<RoomEntry> Function() rooms;
  ListRoomsTool(this.rooms);

  @override
  String get name => 'list_rooms';
  @override
  String get description =>
      'List the chat rooms the user has joined: id, name and is_direct. '
      'Optional query filters by name, case-insensitive. At most 50 rooms '
      'are returned.';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'query': {'type': 'string', 'description': 'name filter (optional)'},
    },
  };

  @override
  Future<String> run(Map<String, dynamic> args) async {
    final q = ((args['query'] as Object?)?.toString() ?? '')
        .trim()
        .toLowerCase();
    final out = [
      for (final r in rooms())
        if (q.isEmpty || r.name.toLowerCase().contains(q))
          {'id': r.id, 'name': r.name, 'is_direct': r.isDirect},
    ].take(maxEntries).toList();
    return jsonEncode(out);
  }
}
