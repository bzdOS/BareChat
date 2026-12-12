// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_locator.dart';
import 'package:barechat/barechat/agent/mcp/mcp_agent_tools.dart';
import 'package:barechat/barechat/agent/mcp/mcp_client.dart';
import 'package:path_provider/path_provider.dart';

typedef HubdStarter =
    Future<McpClient> Function(HubLocation location);

Future<McpClient> _startHubd(HubLocation l) async {
  final t = await StdioMcpTransport.start(l.hubdBin, [], environment: l.env);
  final c = McpClient(t);
  try {
    await c.initialize();
  } catch (_) {
    await c.close();
    rethrow;
  }
  return c;
}

/// Tools from hubd's own MCP server, loaded lazily once per app run. Desktop
/// only; any failure is logged as one line and yields no tools.
class HubAgentTools {
  final Future<HubLocation?> Function() locate;
  final HubdStarter start;
  final bool Function() isDesktop;
  Future<List<AgentTool>>? _loaded;

  HubAgentTools({
    Future<HubLocation?> Function()? locate,
    HubdStarter? start,
    bool Function()? isDesktop,
  }) : locate = locate ?? _defaultLocate,
       start = start ?? _startHubd,
       isDesktop =
           isDesktop ??
           (() => Platform.isLinux || Platform.isMacOS || Platform.isWindows);

  static Future<HubLocation?> _defaultLocate() async {
    final h = Platform.localHostname.toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9-]'),
      '-',
    );
    return locateHub(
      appHubDir: '${(await getApplicationSupportDirectory()).path}/hub',
      node: h.isEmpty ? 'device' : h,
    );
  }

  /// The one process-wide instance used by the chat view.
  static final instance = HubAgentTools();

  Future<List<AgentTool>> load() => _loaded ??= _load();

  Future<List<AgentTool>> _load() async {
    try {
      if (!isDesktop()) return const [];
      final loc = await locate();
      if (loc == null) return const [];
      final client = await start(loc);
      return await mcpAgentTools(client, hubdToolPolicy);
    } catch (e) {
      AgentLog.error('HubAgentTools', 'hub_tools_unavailable', cause: e);
      return const [];
    }
  }
}
