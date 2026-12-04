// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/mcp/mcp_client.dart';

/// Which tools of an MCP server the model may be offered. Anything not named
/// here and not marked readOnlyHint by the server is never exposed.
class McpToolPolicy {
  /// Run without asking.
  final Set<String> readOnly;

  /// Outward: the user is asked first with the exact arguments.
  final Set<String> confirmed;
  const McpToolPolicy({this.readOnly = const {}, this.confirmed = const {}});
}

/// hubd's own MCP server: reading tasks, journal and queue state, plus adding
/// a task and sending to a role queue (after confirmation).
const hubdToolPolicy = McpToolPolicy(
  readOnly: {
    'hub_status',
    'hub_get',
    'hub_context',
    'hub_search',
    'hub_task_get',
    'hub_task_list',
    'hub_whatsnew',
    'hub_inbox',
    'hub_brief',
    'hub_kanban',
    'hub_agenda',
    'hub_trajectory',
    'hub_recall',
    'hub_presence',
  },
  confirmed: {'hub_task_add', 'hub_queue_send'},
);

/// One MCP server tool offered to the model. For outward tools the agent loop
/// (AgentClient._execute) asks the user via [confirmation] before [run] is
/// called, so [run] passes an always-true confirm to the MCP client.
class McpAgentTool extends AgentTool {
  final McpClient client;
  final McpTool tool;
  final bool _outward;
  McpAgentTool(this.client, this.tool, {required bool outward})
    : _outward = outward;

  @override
  String get name => tool.name;
  @override
  String get description => tool.description;
  @override
  Map<String, dynamic> get inputSchema => tool.inputSchema;
  @override
  bool get outward => _outward;

  @override
  ToolConfirmation confirmation(Map<String, dynamic> args) => ToolConfirmation(
    name,
    '${client.serverName.isEmpty ? 'mcp' : client.serverName}: $name',
    const JsonEncoder.withIndent('  ').convert(args),
  );

  @override
  Future<String> run(Map<String, dynamic> args) async {
    try {
      return await client.callTool(name, args, confirm: (_) async => true);
    } on McpException catch (e) {
      throw ToolError(e.message);
    }
  }
}

/// Lists the server's tools and wraps those the [policy] allows. The caller
/// must already have run [McpClient.initialize].
Future<List<AgentTool>> mcpAgentTools(
  McpClient client,
  McpToolPolicy policy,
) async {
  final out = <AgentTool>[];
  for (final t in await client.listTools()) {
    if (policy.confirmed.contains(t.name)) {
      out.add(McpAgentTool(client, t, outward: true));
    } else if (policy.readOnly.contains(t.name) || t.readOnlyHint) {
      out.add(McpAgentTool(client, t, outward: false));
    }
  }
  return out;
}
