// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:barechat/barechat/agent/domain/agent_provider.dart';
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

enum AgentErrorKind {
  badKey,
  network,
  http,
  emptyReply,
  toolLoopCap,

  /// HTTP 403 from OpenCode Go: the key has no active Go subscription.
  noSubscription,
}

class AgentException implements Exception {
  final AgentErrorKind kind;
  final int? status;
  const AgentException(this.kind, [this.status]);

  /// Never contains the key or any response body.
  @override
  String toString() => 'AgentException($kind, $status)';
}

/// Minimal non-streaming client for the Anthropic Messages API and for
/// OpenAI-compatible chat endpoints (REQ-MISC-035). The [http.Client] is
/// injected so tests never touch the network. The key is passed per call and
/// is only ever placed in the auth header (`x-api-key` or `Bearer`).
class AgentClient {
  static const defaultModel = 'claude-sonnet-5-5';
  static final endpoint = Uri.parse('https://api.anthropic.com/v1/messages');

  final http.Client _http;

  /// Selected provider, model and custom base. Mutable: the chat header and
  /// settings change them and the next request uses the new values.
  AgentProvider provider;
  String? _model;
  String? customBase;
  AgentEffort effort;
  final int maxTokens;

  /// App version for the OpenCode Go `User-Agent` (`BareChat/<version>`).
  /// Set by the chat view from the package info; 'unknown' until then.
  String appVersion;

  /// Stable id of the current conversation, sent as `x-opencode-session` to
  /// OpenCode Go only. Kept by AgentStore; null means the header is omitted.
  String? sessionId;

  AgentClient(
    this._http, {
    this.provider = AgentProvider.anthropic,
    String? model,
    this.customBase,
    this.effort = AgentEffort.auto,
    this.maxTokens = 1024,
    this.appVersion = 'unknown',
    this.sessionId,
    this.headersTimeout = defaultHeadersTimeout,
    this.idleTimeout = defaultIdleTimeout,
  }) : _model = model;

  /// Longest wait for the response headers (connect + first byte). A provider
  /// that accepts the connection and never answers fails with
  /// [AgentErrorKind.network] after this, instead of an endless spinner.
  /// Replies are not streamed, so a provider sends the headers only once the
  /// whole answer is ready; a high reasoning effort needs the longer wait.
  static const defaultHeadersTimeout = Duration(seconds: 180);

  /// Longest silence between two body chunks once the headers arrived.
  static const defaultIdleTimeout = Duration(seconds: 60);
  final Duration headersTimeout;
  final Duration idleTimeout;

  /// The model to send; empty for a provider without a default until the
  /// user picks one.
  String get model => _model ?? provider.defaultModel ?? '';
  set model(String? m) => _model = (m == null || m.trim().isEmpty) ? null : m.trim();

  /// True when a request can be built: a model is known and, for custom, the
  /// base URL is valid.
  bool get isConfigured =>
      model.isNotEmpty &&
      (provider.wire == AgentWire.anthropicMessages ||
          openaiBase(provider, customBase) != null);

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
  }) {
    if (provider.wire == AgentWire.openaiChat) {
      return _runOpenai(
        apiKey,
        history,
        tools: tools,
        confirm: confirm,
        onToolResult: onToolResult,
        maxRounds: maxRounds,
      );
    }
    return _runAnthropic(
      apiKey,
      history,
      tools: tools,
      confirm: confirm,
      onToolResult: onToolResult,
      maxRounds: maxRounds,
    );
  }

  /// Runs one tool call; returns (result, isError). Shared by both wires.
  Future<(String, bool)> _runTool(
    ToolRegistry tools,
    String name,
    Map<String, dynamic> args,
    Future<bool> Function(ToolConfirmation)? confirm,
  ) async {
    try {
      return (await _execute(tools, name, args, confirm), false);
    } on ToolError catch (e) {
      return (e.message, true);
    } catch (_) {
      return ('tool failed', true);
    }
  }

  Future<String> _runAnthropic(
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
        final (result, isError) = await _runTool(tools, name, args, confirm);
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

  // START_AGENT_OPENAI_RUN
  // purpose: Tool loop over an OpenAI-compatible chat/completions endpoint.
  // input: same as run().
  // output: final assistant text.
  // sideEffects: network POSTs, tool execution.
  Future<String> _runOpenai(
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
      final body = await _postOpenai(apiKey, messages, useTools ? tools : null);
      final Map message;
      try {
        message = ((body['choices'] as List).first as Map)['message'] as Map;
      } catch (_) {
        throw const AgentException(AgentErrorKind.emptyReply);
      }
      final calls = message['tool_calls'] is List
          ? [
              for (final c in message['tool_calls'] as List)
                if (c is Map) Map<String, dynamic>.from(c),
            ]
          : <Map<String, dynamic>>[];
      if (calls.isEmpty || !useTools) {
        final text = message['content'] is String
            ? message['content'] as String
            : '';
        if (text.trim().isEmpty) {
          throw const AgentException(AgentErrorKind.emptyReply);
        }
        return text;
      }
      if (round >= maxRounds) {
        throw const AgentException(AgentErrorKind.toolLoopCap);
      }
      messages.add({
        'role': 'assistant',
        'content': message['content'],
        'tool_calls': calls,
      });
      for (final c in calls) {
        final fn = c['function'] is Map ? c['function'] as Map : const {};
        final name = fn['name']?.toString() ?? '';
        var args = <String, dynamic>{};
        try {
          final parsed = jsonDecode(fn['arguments']?.toString() ?? '{}');
          if (parsed is Map) args = Map<String, dynamic>.from(parsed);
        } catch (_) {}
        final (result, _) = await _runTool(tools, name, args, confirm);
        onToolResult?.call(name, result);
        messages.add({
          'role': 'tool',
          'tool_call_id': c['id'],
          'content': result,
        });
      }
    }
  }
  // END_AGENT_OPENAI_RUN

  Future<Map> _postOpenai(
    String apiKey,
    List<Map<String, dynamic>> messages,
    ToolRegistry? tools,
  ) async {
    final base = openaiBase(provider, customBase);
    if (base == null) throw const AgentException(AgentErrorKind.emptyReply);
    return _call(
      (abort) => _req(
        'POST',
        Uri.parse('$base/chat/completions'),
        abort,
        headers: {
          'authorization': 'Bearer $apiKey',
          'content-type': 'application/json',
          ..._goHeaders(provider, session: true),
        },
        body: jsonEncode({
          'model': model,
          'max_tokens': maxTokens,
          'messages': messages,
          if (tools != null) 'tools': tools.toOpenAi(),
          ...effortFields(provider, effort),
        }),
      ),
      provider: provider,
    );
  }

  // START_AGENT_GO_HEADERS
  // purpose: Extra request headers only OpenCode Go needs: the client User-Agent and, for chat, the per-conversation session id.
  // input: p: AgentProvider - target provider; session: bool - include x-opencode-session (chat yes, /models no).
  // output: header map; empty for every provider other than openCodeGo.
  // sideEffects: none.
  Map<String, String> _goHeaders(AgentProvider p, {required bool session}) {
    if (p != AgentProvider.openCodeGo) return const {};
    final id = sessionId;
    return {
      'user-agent': 'BareChat/$appVersion',
      if (session && id != null && id.isNotEmpty) 'x-opencode-session': id,
    };
  }
  // END_AGENT_GO_HEADERS

  // START_AGENT_LIST_MODELS
  // purpose: Model ids a provider offers: GET {base}/models for openaiChat, a fixed list for Anthropic (REQ-MISC-036).
  // input: key: String - provider API key; customBase: user URL for the custom provider.
  // output: sorted list of model ids.
  // sideEffects: one network GET for openaiChat providers.
  Future<List<String>> listModels(
    AgentProvider provider,
    String key, {
    String? customBase,
  }) async {
    if (provider.wire == AgentWire.anthropicMessages) {
      return List.of(anthropicModels);
    }
    final goFilter = provider == AgentProvider.openCodeGo;
    final base = openaiBase(provider, customBase);
    if (base == null) throw const AgentException(AgentErrorKind.emptyReply);
    final body = await _call(
      (abort) => _req(
        'GET',
        Uri.parse('$base/models'),
        abort,
        headers: {
          'authorization': 'Bearer $key',
          ..._goHeaders(provider, session: false),
        },
      ),
      provider: provider,
    );
    try {
      final ids = {
        for (final m in body['data'] as List)
          if (m is Map && m['id'] is String && (m['id'] as String).isNotEmpty)
            if (!goFilter || _isGoChatModel(m['id'] as String)) m['id'] as String,
      }.toList()..sort();
      return ids;
    } catch (_) {
      throw const AgentException(AgentErrorKind.emptyReply);
    }
  }
  // END_AGENT_LIST_MODELS

  /// purpose: Tell chat models from the non-chat ids in the OpenCode Go list.
  /// input: id: String - model id.
  /// output: bool - false for ids containing decision or embedding, or ending with -free.
  /// sideEffects: none.
  static bool _isGoChatModel(String id) {
    final l = id.toLowerCase();
    return !l.contains('decision') &&
        !l.contains('embedding') &&
        !l.endsWith('-free');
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
  ) => _call(
    (abort) => _req(
      'POST',
      endpoint,
      abort,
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
        ...effortFields(provider, effort),
      }),
    ),
  );

  http.AbortableRequest _req(
    String method,
    Uri url,
    Future<void> abort, {
    required Map<String, String> headers,
    String? body,
  }) {
    final r = http.AbortableRequest(method, url, abortTrigger: abort);
    r.headers.addAll(headers);
    if (body != null) r.body = body;
    return r;
  }

  /// Collects [stream] into [out]; fails with [TimeoutException] when no
  /// chunk arrives for [idleTimeout] (the timer restarts on every chunk).
  Future<void> _drain(Stream<List<int>> stream, BytesBuilder out) {
    final done = Completer<void>();
    Timer? idle;
    StreamSubscription<List<int>>? sub;
    void fail(Object e) {
      if (!done.isCompleted) done.completeError(e);
    }

    void arm() {
      idle?.cancel();
      idle = Timer(idleTimeout, () => fail(TimeoutException('idle')));
    }

    arm();
    sub = stream.listen(
      (c) {
        out.add(c);
        arm();
      },
      onError: fail,
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
    return done.future.whenComplete(() {
      idle?.cancel();
      sub?.cancel();
    });
  }

  /// Performs the request and maps failures; never carries key or body.
  /// Waits at most [headersTimeout] for the headers and [idleTimeout] between
  /// body chunks; on expiry the request is aborted and the failure is a
  /// [AgentErrorKind.network] error (no retry). A 403 from [provider]
  /// openCodeGo means no Go subscription.
  Future<Map> _call(
    http.AbortableRequest Function(Future<void> abort) build, {
    AgentProvider? provider,
  }) async {
    final aborter = Completer<void>();
    final http.Response res;
    try {
      final streamed = await _http
          .send(build(aborter.future))
          .timeout(headersTimeout);
      final bytes = BytesBuilder(copy: false);
      await _drain(streamed.stream, bytes);
      res = http.Response.bytes(
        bytes.takeBytes(),
        streamed.statusCode,
        headers: streamed.headers,
      );
    } catch (_) {
      if (!aborter.isCompleted) aborter.complete();
      throw const AgentException(AgentErrorKind.network);
    }
    if (res.statusCode == 403 && provider == AgentProvider.openCodeGo) {
      throw AgentException(AgentErrorKind.noSubscription, res.statusCode);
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
