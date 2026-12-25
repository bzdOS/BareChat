// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/mcp/mcp_client.dart';
import 'package:barechat/barechat/app/secure_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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

/// The command and its arguments may hold a token, so both are kept in the
/// platform secure storage, as the model keys are. Neither is ever logged.
class McpConfigStore {
  static const _cmd = 'agent_mcp_stdio_command';
  static const _args = 'agent_mcp_stdio_args';

  /// Replaced by tests.
  static FlutterSecureStorage Function() storage = openSecureStorage;

  /// What earlier builds left in preferences: written to the secure storage,
  /// read back, then erased. A storage that does not take it leaves it there.
  static Future<void> _move(SharedPreferences p, FlutterSecureStorage s) async {
    for (final key in const [_cmd, _args]) {
      final old = p.getString(key);
      if (old == null) continue;
      // A value already there is newer: it was saved after a stopped move.
      var kept = await s.read(key: key);
      if (kept == null) {
        await s.write(key: key, value: old);
        kept = await s.read(key: key);
        if (kept != old) continue;
      }
      await p.remove(key);
    }
  }

  static Future<McpStdioConfig> load() async {
    final p = await SharedPreferences.getInstance();
    String? command, args;
    try {
      final s = storage();
      await _move(p, s);
      command = await s.read(key: _cmd);
      args = await s.read(key: _args);
    } catch (e) {
      AgentLog.error('McpConfigStore', 'command_not_read', cause: e.runtimeType);
    }
    return McpStdioConfig(
      command ?? p.getString(_cmd) ?? '',
      McpStdioConfig.splitArgs(args ?? p.getString(_args) ?? ''),
    );
  }

  /// Throws [McpException] when the secure storage does not take the values.
  static Future<void> save(String command, String args) async {
    final p = await SharedPreferences.getInstance();
    try {
      final s = storage();
      for (final (key, value) in [(_cmd, command.trim()), (_args, args.trim())]) {
        await s.write(key: key, value: value);
        if (await s.read(key: key) != value) {
          throw const McpException('secure storage did not keep the command');
        }
        await p.remove(key);
      }
    } on McpException {
      rethrow;
    } catch (e) {
      throw McpException('secure storage unavailable (${e.runtimeType})');
    }
  }
}
