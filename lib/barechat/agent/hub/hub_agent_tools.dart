// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_agent_tools.dart
// purpose: The agent's hub tools: each is one action of the hub inside the core.
// intent: the same on every platform; nothing is launched and no other path to
//   the hub exists. A tool that writes asks the user first.
// END_AI_HEADER

import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_core.dart';

/// Names of the hub tools offered to the model.
class HubToolNames {
  static const taskAdd = 'hub_task_add';
  static const taskSet = 'hub_task_set';
  static const taskList = 'hub_task_list';
  static const report = 'hub_report';
  static const whatsNew = 'hub_whatsnew';
  static const presence = 'hub_presence';
}

AgentTool? findHubTool(List<AgentTool> tools, String name) {
  for (final t in tools) {
    if (t.name == name) return t;
  }
  return null;
}

/// Adds a task with [text] through the agent's own hub_task_add tool. Returns
/// the new task id (or the raw reply when it has none). Throws on error.
Future<String> addHubTask(AgentTool addTool, String text) async {
  final raw = await addTool.run({'title': text});
  try {
    final j = jsonDecode(raw);
    if (j is Map && j['id'] != null) return '${j['id']}';
  } on FormatException {
    // Not JSON: the reply itself is shown.
  }
  return raw;
}

/// What a chat saved before steps carried their source may hold of the hub:
/// the tools of [HubAgentTools] and, before them, those of hubd's own MCP
/// server that the chat offered. The chat was given no other server's tools.
/// Exact names, for those old records only.
const recordedHubToolNames = {
  HubToolNames.taskAdd,
  HubToolNames.taskSet,
  HubToolNames.taskList,
  HubToolNames.report,
  HubToolNames.whatsNew,
  HubToolNames.presence,
  'hub_status',
  'hub_get',
  'hub_context',
  'hub_search',
  'hub_task_get',
  'hub_inbox',
  'hub_brief',
  'hub_kanban',
  'hub_agenda',
  'hub_trajectory',
  'hub_recall',
  'hub_queue_send',
};

/// [value] when it can only be an identifier: what a model puts in an id field
/// is not to be trusted to be one.
String? hubObjectId(Object? value) =>
    value is String && RegExp(r'^[A-Za-z0-9_.:-]{1,64}$').hasMatch(value)
    ? value
    : null;

/// The id the hub's answer to an added task carries.
String? hubAnswerId(String? result) {
  if (result == null) return null;
  try {
    final j = jsonDecode(result);
    return j is Map ? hubObjectId(j['id']) : null;
  } on FormatException {
    return null;
  }
}

class HubTool extends AgentTool {
  @override
  AgentToolSource get source => AgentToolSource.hub;

  @override
  String? objectId(Map<String, dynamic> args, String? result) =>
      switch (action) {
        'task_add' => hubAnswerId(result),
        'task_set' => hubObjectId(args['id']),
        'report' => hubObjectId(args['task']),
        _ => null,
      };

  @override
  final String name;
  @override
  final String description;
  @override
  final Map<String, dynamic> inputSchema;
  @override
  final bool outward;
  final String action;
  final HubCore? core;

  HubTool({
    required this.name,
    required this.action,
    required this.description,
    required this.inputSchema,
    this.outward = false,
    this.core,
  });

  @override
  ToolConfirmation confirmation(Map<String, dynamic> args) => ToolConfirmation(
    name,
    'hub: ${args['project'] ?? args['id'] ?? name}',
    const JsonEncoder.withIndent('  ').convert(args),
  );

  @override
  Future<String> run(Map<String, dynamic> args) async {
    try {
      return jsonEncode(await (core ?? HubCore.instance).call(action, args));
    } on HubError catch (e) {
      throw HubToolError(e);
    }
  }
}

/// A hub tool that failed: the model hears the core's words, a screen reads
/// [cause] and says them in the app's language.
class HubToolError extends ToolError {
  final HubError cause;
  HubToolError(this.cause) : super(cause.message);
}

class HubAgentTools {
  /// The core to call; null: [HubCore.instance] at the time of the call.
  final HubCore? core;
  const HubAgentTools({this.core});

  static const instance = HubAgentTools();

  Future<List<AgentTool>> load() async => tools();

  // START_HUB_AGENT_TOOLS_LIST
  /// purpose: the tool set with its argument schemas.
  List<AgentTool> tools() {
    const text = {'type': 'string'};
    const priority = {
      'type': 'string',
      'enum': ['low', 'normal', 'high'],
    };
    Map<String, dynamic> object(
      Map<String, dynamic> properties, [
      List<String> required = const [],
    ]) => {
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
    };
    HubTool tool(
      String name,
      String action,
      String description,
      Map<String, dynamic> schema, {
      bool outward = false,
    }) => HubTool(
      name: name,
      action: action,
      description: description,
      inputSchema: schema,
      outward: outward,
      core: core,
    );
    return [
      tool(
        HubToolNames.taskAdd,
        'task_add',
        'Add a task to the hub.',
        object(
          {
            'title': text,
            'project': text,
            'priority': priority,
            'assignee': text,
          },
          ['title'],
        ),
        outward: true,
      ),
      tool(
        HubToolNames.taskSet,
        'task_set',
        'Change a hub task: status, title, priority or assignee.',
        object(
          {
            'id': text,
            'status': {
              'type': 'string',
              'enum': ['open', 'in_progress', 'blocked', 'done', 'closed'],
            },
            'title': text,
            'priority': priority,
            'assignee': text,
          },
          ['id'],
        ),
        outward: true,
      ),
      tool(
        HubToolNames.taskList,
        'task_list',
        'List hub tasks, of one project or of the whole hub.',
        object({
          'project': text,
          'status': {
            'type': 'string',
            'enum': ['open', 'closed'],
          },
        }),
      ),
      tool(
        HubToolNames.report,
        'report',
        'Write an entry to the hub journal.',
        object(
          {'text': text, 'project': text, 'kind': text, 'task': text},
          ['text'],
        ),
        outward: true,
      ),
      tool(
        HubToolNames.whatsNew,
        'whatsnew',
        'Recent hub journal entries and tasks.',
        object({
          'project': text,
          'limit': {'type': 'integer'},
        }),
      ),
      tool(
        HubToolNames.presence,
        'presence',
        'Who is in the hub now.',
        object({}),
      ),
    ];
  }

  // END_HUB_AGENT_TOOLS_LIST
}
