// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'reminders.dart';
import 'room_access.dart';
import 'text_cut.dart';
import 'shown_text.dart';

export 'reminders.dart';

/// A tool call failed in a way the model should hear about (bad arguments,
/// unknown room). The message goes back to the model as an error result.
class ToolError implements Exception {
  final String message;
  const ToolError(this.message);
  @override
  String toString() => 'ToolError($message)';
}

/// What the user is asked to approve before a tool runs: for an outward tool
/// the exact room and the exact text that would be sent; for a tool that reads
/// ([read]) the chat the agent asks to read.
class ToolConfirmation {
  final String toolName;
  final String room;
  final String text;

  /// True when the user is asked to let the agent read [room], not to send
  /// [text] into it.
  final bool read;

  /// The id of the room asked about, when it is one room: the card says its
  /// address, which a name does not.
  final String? roomId;

  /// What the model hears when the user declines; null: "declined by user".
  final String? declinedText;

  /// Runs after the user said yes and before the tool: the place to remember
  /// the consent.
  final Future<void> Function()? onApproved;

  const ToolConfirmation(
    this.toolName,
    this.room,
    this.text, {
    this.read = false,
    this.roomId,
    this.declinedText,
    this.onApproved,
  });
}

/// A capability the model may call on the device.
/// Where a tool comes from. What may be kept of a call depends on this, never
/// on the tool's name or on what it answered.
enum AgentToolSource { app, hub, mcp }

abstract class AgentTool {
  String get name;
  String get description;

  /// JSON schema of the arguments.
  Map<String, dynamic> get inputSchema;

  /// True when the tool acts on the owner's behalf outside the device. Such a
  /// tool never runs without an explicit confirmation by the user.
  bool get outward => false;

  AgentToolSource get source => AgentToolSource.app;

  /// The id of the one object a call was about, when the tool has such a thing:
  /// an identifier only, never a text. [result] is null for a refused call.
  String? objectId(Map<String, dynamic> args, String? result) => null;

  /// Only for outward tools: the exact request shown to the user. Throws
  /// [ToolError] when the arguments are unusable.
  ToolConfirmation confirmation(Map<String, dynamic> args) =>
      throw UnsupportedError('local tool has no confirmation');

  /// A tool that reads what other people wrote asks first, once per chat: the
  /// request to show the user, or null when nothing needs asking. Throws
  /// [ToolError] when the arguments are unusable. Unlike [outward], the tool
  /// decides per call.
  Future<ToolConfirmation?> consent(Map<String, dynamic> args) async => null;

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
  int get length => _tools.length;
  AgentTool? byName(String name) => _tools[name];
  /// The tools by name. The request carries them in this one order, whatever
  /// order the MCP and hub tools were discovered in: the tool list is the start
  /// of the prompt, and a provider reuses its cached prefix only when every byte
  /// of it is the same as in the last request.
  List<AgentTool> get _sorted =>
      _tools.values.toList()..sort((a, b) => a.name.compareTo(b.name));

  List<Map<String, dynamic>> toApi() => [for (final t in _sorted) t.toApi()];
  List<Map<String, dynamic>> toOpenAi() => [
    for (final t in _sorted) t.toOpenAi(),
  ];
}

/// The device's clock and zone, for the model. It has no other way to know the
/// date, and the system prompt must stay the same bytes from request to request
/// (a provider reuses its cached prefix only then), so the time is a tool.
class CurrentTimeTool extends AgentTool {
  CurrentTimeTool({DateTime Function()? now}) : _now = now ?? DateTime.now;
  final DateTime Function() _now;

  @override
  String get name => 'current_time';
  @override
  String get description =>
      "The device's current local date, time, weekday and UTC offset. Call it "
      'before setting a reminder for a time given relative to now or by a '
      'weekday ("in an hour", "tomorrow at 9").';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': <String, dynamic>{},
  };

  @override
  Future<String> run(Map<String, dynamic> args) async {
    final t = _now();
    return '${localIso(t)} (${_weekday(t)}, ${t.timeZoneName})';
  }
}

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
String _weekday(DateTime t) => _weekdays[t.weekday - 1];

/// [t] as local ISO 8601 with its UTC offset ("2026-12-09T09:00:00+03:00").
String localIso(DateTime t) {
  final l = t.toLocal();
  final off = l.timeZoneOffset;
  final sign = off.isNegative ? '-' : '+';
  final h = off.inHours.abs().toString().padLeft(2, '0');
  final m = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
  final base = l.toIso8601String();
  final dot = base.indexOf('.');
  final clock = dot < 0 ? base : base.substring(0, dot);
  return '$clock$sign$h:$m';
}

/// A reminder that rings: stored, and put on the clock. If nothing can ring
/// (notifications off, the system refused) it is not stored and the model hears
/// why; it says how it will ring (system, or only while the app runs).
class CreateReminderTool extends AgentTool {
  /// iOS holds 64 pending local notifications; a few stay free for the rest.
  static const maxUpcoming = 60;
  static const maxTitle = 500;

  final ReminderStore store;
  final ReminderScheduler scheduler;
  final DateTime Function() _now;
  CreateReminderTool(this.store, this.scheduler, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  @override
  String get name => 'create_reminder';
  @override
  String get description =>
      'Set a reminder: the device shows a notification with the title at the '
      'given time. time is an ISO 8601 date-time with the UTC offset; without '
      "an offset it is the device's local time. It must be in the future: "
      'call current_time first for anything relative to now.';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'title': {'type': 'string', 'description': 'what to remind of'},
      'time': {'type': 'string', 'description': 'ISO 8601 date-time'},
    },
    'required': ['title', 'time'],
  };

  @override
  Future<String> run(Map<String, dynamic> args) async {
    final title = (args['title'] as Object?)?.toString().trim() ?? '';
    final time = DateTime.tryParse((args['time'] as Object?)?.toString() ?? '');
    if (title.isEmpty) throw const ToolError('title is required');
    if (title.length > maxTitle) {
      throw const ToolError('title is too long (500 characters at most)');
    }
    if (time == null) throw const ToolError('time must be ISO 8601');
    final now = _now();
    if (!time.isAfter(now)) {
      throw ToolError(
        'time is not in the future; it is now ${localIso(now)}',
      );
    }
    if ((await store.upcoming()).length >= maxUpcoming) {
      throw const ToolError(
        'there are $maxUpcoming upcoming reminders already; cancel one first',
      );
    }
    final r = await store.add(title, time);
    final ReminderDelivery how;
    try {
      how = await scheduler.schedule(r);
    } on ReminderScheduleException catch (e) {
      await store.remove(r.id);
      throw ToolError('the reminder was not set: ${e.message}');
    } catch (_) {
      await store.remove(r.id);
      throw const ToolError('the reminder was not set: it could not be scheduled');
    }
    final when = localIso(time);
    return switch (how) {
      ReminderDelivery.os =>
        'Reminder set (id ${r.id}): "$title" at $when. The device will '
            'notify at that time, even with the app closed.',
      ReminderDelivery.whileRunning =>
        'Reminder set (id ${r.id}): "$title" at $when. This device can '
            'notify only while the app is running; tell the user so.',
    };
  }
}

/// Local, read-only: the reminders still to come.
class ListRemindersTool extends AgentTool {
  final ReminderStore store;
  ListRemindersTool(this.store);

  @override
  String get name => 'list_reminders';
  @override
  String get description =>
      'List the upcoming reminders: id, title and local time, soonest first.';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': <String, dynamic>{},
  };

  @override
  Future<String> run(Map<String, dynamic> args) async {
    final list = await store.upcoming();
    if (list.isEmpty) return 'No upcoming reminders.';
    return jsonEncode([
      for (final r in list)
        {'id': r.id, 'title': r.title, 'time': localIso(r.time)},
    ]);
  }
}

/// Takes an upcoming reminder off the clock and out of the store.
class CancelReminderTool extends AgentTool {
  final ReminderStore store;
  final ReminderScheduler scheduler;
  CancelReminderTool(this.store, this.scheduler);

  @override
  String get name => 'cancel_reminder';
  @override
  String get description =>
      'Cancel an upcoming reminder by its id (from list_reminders or '
      'create_reminder).';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'id': {'type': 'integer'},
    },
    'required': ['id'],
  };

  @override
  Future<String> run(Map<String, dynamic> args) async {
    final raw = args['id'];
    final id = raw is num ? raw.toInt() : int.tryParse(raw?.toString() ?? '');
    if (id == null) throw const ToolError('id must be an integer');
    final upcoming = await store.upcoming();
    final r = upcoming.where((x) => x.id == id).firstOrNull;
    if (r == null) throw const ToolError('no upcoming reminder has that id');
    try {
      await scheduler.cancel(id);
    } catch (_) {
      throw const ToolError(
        'the reminder is still set: the system did not let it go',
      );
    }
    await store.remove(id);
    return 'Reminder cancelled: "${r.title}"';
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
    final text = plainText((args['text'] as Object?)?.toString() ?? '');
    if (text.trim().isEmpty) throw const ToolError('text is required');
    final room = roomName(id);
    if (room == null) throw const ToolError('unknown room');
    return ToolConfirmation(name, room, text, roomId: id);
  }

  @override
  Future<String> run(Map<String, dynamic> args) async {
    final c = confirmation(args);
    await sender(args['room_id'] as String, c.text);
    return 'Message sent to ${c.room}';
  }
}

/// One chat as the model sees it in the list: a joined Matrix room or one of
/// the user's conversations with the agent. [lastText] and [lastSender] are
/// content: the list shows them only for a chat the agent may read.
class RoomEntry {
  final String id;
  final String name;
  final bool isDirect;

  /// Messages not read yet; 0 when none or not known.
  final int unread;

  /// Time of the last activity, milliseconds since the epoch; 0 when unknown.
  final int activity;

  /// One of the user's conversations with the agent ([id] is `agent:<id>`).
  final bool isAgentChat;

  /// The conversation the model is in right now.
  final bool isCurrent;
  final String? lastText;
  final String? lastSender;
  const RoomEntry(
    this.id,
    this.name, {
    this.isDirect = false,
    this.unread = 0,
    this.activity = 0,
    this.isAgentChat = false,
    this.isCurrent = false,
    this.lastText,
    this.lastSender,
  });
}

/// Local, read-only: lists the user's chats so the model can find a room_id and
/// see what is unread. Needs no confirmation; it names the chats and counts
/// what is unread but shows a message only from a chat the agent may read.
class ListRoomsTool extends AgentTool {
  static const maxEntries = 50;
  static const maxPreview = 120;
  final List<RoomEntry> Function() rooms;

  /// The user's conversations with the agent, when the app has them.
  final Future<List<RoomEntry>> Function()? agentChats;
  final AgentRoomAccess? access;

  /// Whether a Matrix account is signed in; null is "yes". When it is not, the
  /// list holds the conversations with the agent only, and says so: the model
  /// must not take the missing rooms for rooms the user does not have.
  final bool Function()? matrixSignedIn;
  ListRoomsTool(
    this.rooms, {
    this.agentChats,
    this.access,
    this.matrixSignedIn,
  });

  /// What the model is told when [matrixSignedIn] is false.
  static const signedOutNote =
      'The user is not signed in to a Matrix account in this app, so their '
      'Matrix chats are not available to you; only their conversations with '
      'you are listed. If they ask about their other chats, say that they '
      'have to sign in first.';

  @override
  String get name => 'list_rooms';
  @override
  String get description =>
      "List the user's chats, most recently active first: the rooms they "
      'have joined and their conversations with you (id "agent:…", '
      'is_current marks this one). Each has id, name, is_direct, unread '
      '(messages not read yet), last_active and readable: true when '
      'read_room works without asking the user, and only then last_message. '
      'Options: query filters by name, case-insensitive; only_unread keeps '
      'the chats with unread messages. At most 50 are returned.';
  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': {
      'query': {'type': 'string', 'description': 'name filter (optional)'},
      'only_unread': {
        'type': 'boolean',
        'description': 'only chats with unread messages (optional)',
      },
    },
  };

  @override
  Future<String> run(Map<String, dynamic> args) async {
    final q = ((args['query'] as Object?)?.toString() ?? '')
        .trim()
        .toLowerCase();
    final onlyUnread = args['only_unread'] == true;
    final List<RoomEntry> all;
    try {
      final chats = agentChats;
      all = [...rooms(), if (chats != null) ...await chats()];
    } catch (_) {
      // Not an empty list: the model would tell the user they have no chats.
      throw const ToolError('the chat list is not available right now');
    }
    final signedOut = matrixSignedIn != null && !matrixSignedIn!();
    if (all.isEmpty) {
      if (signedOut) return '$signedOutNote There are no conversations yet.';
      return 'No joined rooms in the chat list yet. If the user has chats, '
          'the list is still loading: say so and try again in a moment.';
    }
    final shown = [
      for (final r in all)
        if ((q.isEmpty || r.name.toLowerCase().contains(q)) &&
            (!onlyUnread || r.unread > 0))
          r,
    ]..sort((a, b) => b.activity.compareTo(a.activity));
    final out = <Map<String, dynamic>>[];
    for (final r in shown.take(maxEntries)) {
      final readable = access != null
          ? await access!.allows(r.id)
          : AgentRoomAccess.isAgentChat(r.id);
      final last = r.lastText;
      out.add({
        'id': r.id,
        'name': r.name,
        'is_direct': r.isDirect,
        if (r.isAgentChat) 'is_agent_chat': true,
        if (r.isCurrent) 'is_current': true,
        'unread': r.unread,
        if (r.activity > 0)
          'last_active': localIso(
            DateTime.fromMillisecondsSinceEpoch(r.activity),
          ),
        'readable': readable,
        if (readable && last != null && last.isNotEmpty)
          'last_message': {
            if (r.lastSender != null) 'from': r.lastSender,
            'text': oneLine(last, maxPreview),
          },
      });
    }
    if (signedOut) return jsonEncode({'note': signedOutNote, 'chats': out});
    if (out.isEmpty && onlyUnread && q.isEmpty) return 'No unread chats.';
    return jsonEncode(out);
  }
}
