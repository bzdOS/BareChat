// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:http/http.dart' as http;

/// One turn of an agent conversation. [role] is `user` or `assistant`.
/// [isError] marks a locally generated error line: it is shown in the chat
/// but is never sent back to the model as history.
class AgentMessage {
  final String role;
  final String text;
  final bool isError;
  final String? toolName;
  const AgentMessage(
    this.role,
    this.text, {
    this.isError = false,
    this.toolName,
  });

  Map<String, dynamic> toJson() => {
    'role': role,
    'text': text,
    if (isError) 'error': true,
    if (toolName != null) 'tool': toolName,
  };

  factory AgentMessage.fromJson(Map<String, dynamic> j) => AgentMessage(
    j['role'] as String,
    j['text'] as String,
    isError: j['error'] == true,
    toolName: j['tool'] as String?,
  );
}

enum AgentErrorKind { badKey, network, http, emptyReply, toolLoopCap }

class AgentException implements Exception {
  final AgentErrorKind kind;
  final int? status;
  const AgentException(this.kind, [this.status]);

  /// Never contains the key or any response body.
  @override
  String toString() => 'AgentException($kind, $status)';
}

/// Minimal non-streaming client for the Messages API. The [http.Client] is
/// injected so tests never touch the network. The key is passed per call and
/// is only ever placed in the `x-api-key` header.
class AgentClient {
  static const defaultModel = 'claude-sonnet-5-5';
  static final endpoint = Uri.parse('https://api.anthropic.com/v1/messages');

  final http.Client _http;
  final String model;
  final int maxTokens;

  AgentClient(this._http, {this.model = defaultModel, this.maxTokens = 1024});

  static const maxToolRounds = 8;

  Future<String> send(String apiKey, List<AgentMessage> history) => run(
    apiKey,
    history,
  );

  /// Conversation with tools: when the model asks for a tool the client runs
  /// it (outward tools only after [confirm] returns true) and sends the
  /// result back, until the model answers with text. More than [maxRounds]
  /// tool rounds throws [AgentErrorKind.toolLoopCap].
  Future<String> run(
    String apiKey,
    List<AgentMessage> history, {
    ToolRegistry? tools,
    Future<bool> Function(ToolConfirmation)? confirm,
    void Function(String toolName, String result)? onToolResult,
    int maxRounds = maxToolRounds,
  }) async {
    final messages = <Map<String, dynamic>>[
      for (final m in history)
        if (!m.isError && m.role != 'tool')
          {'role': m.role, 'content': m.text},
    ];
    final useTools = tools != null && !tools.isEmpty;
    for (var round = 0; ; round++) {
      final body = await _post(apiKey, messages, useTools ? tools : null);
      final content = _blocks(body);
      final uses = [
        for (final b in content)
          if (b['type'] == 'tool_use') b,
      ];
      if (uses.isEmpty || !useTools) return _text(content);
      if (round >= maxRounds) {
        throw const AgentException(AgentErrorKind.toolLoopCap);
      }
      messages.add({'role': 'assistant', 'content': content});
      final results = <Map<String, dynamic>>[];
      for (final u in uses) {
        final name = u['name']?.toString() ?? '';
        final args = u['input'] is Map
            ? Map<String, dynamic>.from(u['input'] as Map)
            : <String, dynamic>{};
        var isError = false;
        String result;
        try {
          result = await _execute(tools, name, args, confirm);
        } on ToolError catch (e) {
          isError = true;
          result = e.message;
        } catch (_) {
          isError = true;
          result = 'tool failed';
        }
        onToolResult?.call(name, result);
        results.add({
          'type': 'tool_result',
          'tool_use_id': u['id'],
          'content': result,
          if (isError) 'is_error': true,
        });
      }
      messages.add({'role': 'user', 'content': results});
    }
  }

  Future<String> _execute(
    ToolRegistry tools,
    String name,
    Map<String, dynamic> args,
    Future<bool> Function(ToolConfirmation)? confirm,
  ) async {
    final tool = tools.byName(name);
    if (tool == null) throw const ToolError('unknown tool');
    if (tool.outward) {
      final c = tool.confirmation(args);
      final ok = confirm != null && await confirm(c);
      if (!ok) return 'declined by user';
    }
    return tool.run(args);
  }

  Future<Map> _post(
    String apiKey,
    List<Map<String, dynamic>> messages,
    ToolRegistry? tools,
  ) async {
    final http.Response res;
    try {
      res = await _http.post(
        endpoint,
        headers: {
          'x-api-key': apiKey,
          'anthropic-version': '2023-06-01',
          'content-type': 'application/json',
        },
        body: jsonEncode({
          'model': model,
          'max_tokens': maxTokens,
          'messages': messages,
          if (tools != null) 'tools': tools.toApi(),
        }),
      );
    } catch (_) {
      throw const AgentException(AgentErrorKind.network);
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw AgentException(AgentErrorKind.badKey, res.statusCode);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AgentException(AgentErrorKind.http, res.statusCode);
    }
    try {
      return jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    } catch (_) {
      throw const AgentException(AgentErrorKind.emptyReply);
    }
  }

  List<Map<String, dynamic>> _blocks(Map body) {
    try {
      return [
        for (final b in body['content'] as List)
          if (b is Map) Map<String, dynamic>.from(b),
      ];
    } catch (_) {
      throw const AgentException(AgentErrorKind.emptyReply);
    }
  }

  String _text(List<Map<String, dynamic>> content) {
    final text = content
        .where((b) => b['type'] == 'text')
        .map((b) => b['text']?.toString() ?? '')
        .join();
    if (text.trim().isEmpty) {
      throw const AgentException(AgentErrorKind.emptyReply);
    }
    return text;
  }
}
