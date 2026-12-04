// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:shared_preferences/shared_preferences.dart';

/// The stdio server command the user configured (desktop only). The command
/// and its arguments are kept apart; arguments are split on whitespace.
class McpStdioConfig {
  final String command;
  final List<String> args;
  const McpStdioConfig(this.command, this.args);
  bool get isSet => command.isNotEmpty;

  static List<String> splitArgs(String s) =>
      s.trim().isEmpty ? const [] : s.trim().split(RegExp(r'\s+'));
}

class McpConfigStore {
  static const _cmd = 'agent_mcp_stdio_command';
  static const _args = 'agent_mcp_stdio_args';

  static Future<McpStdioConfig> load() async {
    final p = await SharedPreferences.getInstance();
    return McpStdioConfig(
      p.getString(_cmd) ?? '',
      McpStdioConfig.splitArgs(p.getString(_args) ?? ''),
    );
  }

  static Future<void> save(String command, String args) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_cmd, command.trim());
    await p.setString(_args, args.trim());
  }
}
