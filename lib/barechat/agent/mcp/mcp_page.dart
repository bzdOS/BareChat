// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/barechat/ui/widgets/settings_shell.dart';
import 'package:barechat/barechat/agent/mcp/mcp_client.dart';
import 'package:barechat/barechat/agent/mcp/mcp_config_store.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentMcpIds, AgentMcpKeys;
import 'package:barechat/barechat/ui/utils.dart';

/// Opens a transport for the configured command. Replaced in tests.
typedef McpConnector = Future<McpTransport> Function(McpStdioConfig config);

Future<McpTransport> _stdioConnector(McpStdioConfig c) =>
    StdioMcpTransport.start(c.command, c.args);

/// Settings for the stdio server command, plus the server's tool list. Tapping
/// a tool asks for arguments and then for an explicit confirmation.
class McpPage extends StatefulWidget {
  final McpConnector connector;
  const McpPage({super.key, this.connector = _stdioConnector});

  @override
  State<McpPage> createState() => _McpPageState();
}

class _McpPageState extends State<McpPage> {
  final _cmd = TextEditingController();
  final _args = TextEditingController();
  McpClient? _client;
  List<McpTool> _tools = [];
  String? _error;
  String? _result;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    McpConfigStore.load().then((c) {
      if (!mounted) return;
      _cmd.text = c.command;
      _args.text = c.args.join(' ');
    });
  }

  @override
  void dispose() {
    _cmd.dispose();
    _args.dispose();
    _client?.close();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
      _tools = [];
    });
    await _client?.close();
    _client = null;
    try {
      await McpConfigStore.save(_cmd.text, _args.text);
      final cfg = await McpConfigStore.load();
      if (!cfg.isSet) throw const McpException('no command');
      final c = McpClient(await widget.connector(cfg));
      _client = c;
      await c.initialize();
      final tools = await c.listTools();
      if (mounted) setState(() => _tools = tools);
    } on McpException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(McpCallRequest r) async {
    final l10n = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => withContainerSemanticsId(
        AgentMcpIds.mcpConfirmDialog,
        AlertDialog(
          key: AgentMcpKeys.mcpConfirmDialog,
          title: Text(l10n.agentMcpConfirmTitle),
          content: Text('${r.toolName}\n${jsonEncode(r.arguments)}'),
          actions: [
            withSemanticsId(
              AgentMcpIds.mcpConfirmNo,
              TextButton(
                key: AgentMcpKeys.mcpConfirmNo,
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(l10n.agentMcpDeny),
              ),
            ),
            withSemanticsId(
              AgentMcpIds.mcpConfirmYes,
              FilledButton(
                key: AgentMcpKeys.mcpConfirmYes,
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(l10n.agentMcpAllow),
              ),
            ),
          ],
        ),
      ),
    );
    return ok == true;
  }

  Future<void> _call(McpTool t) async {
    final l10n = L10n.of(context);
    // The field owns its text: a controller of ours would be disposed while the
    // closing dialog still draws the field.
    var input = '{}';
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t.name),
        content: withSemanticsId(
          AgentMcpIds.mcpArgsInput,
          TextFormField(
            key: AgentMcpKeys.mcpArgsInput,
            initialValue: input,
            onChanged: (v) => input = v,
            decoration: InputDecoration(labelText: l10n.agentMcpArguments),
          ),
        ),
        actions: [
          withSemanticsId(
            AgentMcpIds.mcpArgsOk,
            FilledButton(
              key: AgentMcpKeys.mcpArgsOk,
              onPressed: () => Navigator.pop(ctx, input),
              child: Text(l10n.agentMcpCall),
            ),
          ),
        ],
      ),
    );
    if (raw == null || _client == null) return;
    final Map<String, dynamic> args;
    try {
      args = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      setState(() => _error = l10n.agentMcpBadArguments);
      return;
    }
    try {
      final r = await _client!.callTool(t.name, args, confirm: _confirm);
      if (mounted) setState(() => _result = r);
    } on McpDeclined {
      if (mounted) setState(() => _result = l10n.agentMcpDeclined);
    } on McpException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.agentMcpTitle)),
      body: BCSettingsTheme(
        child: BCSettingsList(
        children: [
          BCSettingsCard(children: [
          withSemanticsId(
            AgentMcpIds.mcpCommand,
            TextField(
              key: AgentMcpKeys.mcpCommand,
              controller: _cmd,
              decoration: InputDecoration(labelText: l10n.agentMcpCommand),
            ),
          ),
          withSemanticsId(
            AgentMcpIds.mcpArgs,
            TextField(
              key: AgentMcpKeys.mcpArgs,
              controller: _args,
              decoration: InputDecoration(labelText: l10n.agentMcpCommandArgs),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: withSemanticsId(
              AgentMcpIds.mcpConnect,
              FilledButton(
                key: AgentMcpKeys.mcpConnect,
                onPressed: _busy ? null : _connect,
                child: Text(l10n.agentMcpConnect),
              ),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: withSemanticsId(
                AgentMcpIds.mcpError,
                Text(_error!, key: AgentMcpKeys.mcpError),
              ),
            ),
          if (_result != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: withSemanticsId(
                AgentMcpIds.mcpResult,
                SelectableText(_result!, key: AgentMcpKeys.mcpResult),
              ),
            ),
          ]),
          for (final t in _tools)
            BCSettingsCard(children: [withSemanticsId(
              AgentMcpIds.mcpTool,
              ListTile(
                key: AgentMcpKeys.mcpTool(t.name),
                leading: const BCSettingsPlate(Icon(Icons.build_outlined)),
                title: Text(t.name),
                subtitle: Text(
                  t.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => _call(t),
              ),
            )]),
        ],
        ),
      ),
    );
  }
}
