// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';

/// One turn of an agent conversation. [role] is `user` or `assistant`.
/// [isError] marks a locally generated error line: it is shown in the chat
/// but is never sent back to the model as history.
class AgentMessage {
  final String role;
  final String text;
  final bool isError;
  final String? toolName;

  /// Of a `tool` step: where the tool came from, the object the call was
  /// about, and whether it was refused (null: not recorded).
  final AgentToolSource? source;
  final String? objectId;
  final bool? refused;

  const AgentMessage(
    this.role,
    this.text, {
    this.isError = false,
    this.toolName,
    this.source,
    this.objectId,
    this.refused,
  });

  /// What is written to the device. The hub keeps its own data, so of a hub
  /// step no text is written: the tool, the object and the outcome only.
  Map<String, dynamic> toJson() => {
    'role': role,
    'text': source == AgentToolSource.hub ? '' : text,
    if (isError) 'error': true,
    if (toolName != null) 'tool': toolName,
    if (source != null) 'source': source!.name,
    if (objectId != null) 'object': objectId,
    if (refused != null) 'refused': refused,
  };

  factory AgentMessage.fromJson(Map<String, dynamic> j) => AgentMessage(
    j['role'] as String,
    j['text'] as String,
    isError: j['error'] == true,
    toolName: j['tool'] as String?,
    source: AgentToolSource.values.asNameMap()[j['source']],
    objectId: j['object'] as String?,
    refused: j['refused'] as bool?,
  );
}

enum AgentErrorKind {
  badKey,
  network,
  http,
  emptyReply,

  /// The provider stopped the reply at the limit ([AgentClient.maxTokens])
  /// before the model wrote any text: the thinking took all of it.
  outOfTokens,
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

/// How long a provider keeps a cached prompt prefix after the last request that
/// used it. Every request that reads the prefix renews it at no cost; the
/// longer life costs twice the base input price to write instead of 1.25 times.
/// A person chatting with an agent pauses for minutes at a time, so the hour is
/// the default, as in Claude Code's main conversation.
enum AgentCacheTtl {
  fiveMinutes(null),
  oneHour('1h');

  const AgentCacheTtl(this.wire);

  /// The `ttl` field of the Anthropic `cache_control`; absent for the default
  /// five minutes.
  final String? wire;

  /// The `cache_control` object of a breakpoint.
  Map<String, dynamic> get control => {
    'type': 'ephemeral',
    if (wire != null) 'ttl': wire,
  };
}

/// What one request (or the sum of several) cost in tokens, as the provider
/// reports it. [inputTokens] counts every prompt token the request carried,
/// cached or not, so [cachedShare] is the part the provider did not have to
/// read again.
class AgentUsage {
  /// Prompt tokens in all: read from the cache, written to it, and uncached.
  final int inputTokens;

  /// Prompt tokens answered from the cache.
  final int cachedTokens;

  /// Prompt tokens written to the cache by this request.
  final int cacheWriteTokens;
  final int outputTokens;
  const AgentUsage({
    this.inputTokens = 0,
    this.cachedTokens = 0,
    this.cacheWriteTokens = 0,
    this.outputTokens = 0,
  });

  static const none = AgentUsage();

  /// True when the provider reported nothing (a stub, an older server).
  bool get isEmpty => inputTokens == 0 && outputTokens == 0;

  /// Share of the prompt that came from the cache, 0..1.
  double get cachedShare => inputTokens == 0 ? 0 : cachedTokens / inputTokens;

  AgentUsage operator +(AgentUsage o) => AgentUsage(
    inputTokens: inputTokens + o.inputTokens,
    cachedTokens: cachedTokens + o.cachedTokens,
    cacheWriteTokens: cacheWriteTokens + o.cacheWriteTokens,
    outputTokens: outputTokens + o.outputTokens,
  );

  static int _n(Object? v) => v is num ? v.toInt() : 0;

  /// The `usage` object of an Anthropic Messages response: `input_tokens` is
  /// only what came after the last breakpoint, the cached parts are counted
  /// apart, and the three add up to the whole prompt.
  factory AgentUsage.fromAnthropic(Object? usage) {
    if (usage is! Map) return none;
    final read = _n(usage['cache_read_input_tokens']);
    final write = _n(usage['cache_creation_input_tokens']);
    return AgentUsage(
      inputTokens: _n(usage['input_tokens']) + read + write,
      cachedTokens: read,
      cacheWriteTokens: write,
      outputTokens: _n(usage['output_tokens']),
    );
  }

  /// The `usage` object of an OpenAI-style chat/completions response.
  /// `prompt_tokens` is the whole prompt; the cached part is reported under
  /// `prompt_tokens_details.cached_tokens` (OpenAI, OpenRouter, Z.ai) or
  /// `prompt_cache_hit_tokens` (DeepSeek-style servers).
  factory AgentUsage.fromOpenai(Object? usage) {
    if (usage is! Map) return none;
    final details = usage['prompt_tokens_details'];
    final detailMap = details is Map ? details : const {};
    final cached = _n(detailMap['cached_tokens']) != 0
        ? _n(detailMap['cached_tokens'])
        : _n(usage['prompt_cache_hit_tokens']);
    return AgentUsage(
      inputTokens: _n(usage['prompt_tokens']),
      cachedTokens: cached,
      cacheWriteTokens: _n(detailMap['cache_write_tokens']),
      outputTokens: _n(usage['completion_tokens']),
    );
  }
}

/// The one-request layer under [AgentClient] (REQ-MISC-035): the HTTP call to
/// a provider, with its headers and idle timeouts, its abort and the
/// classification of the failure, is done by the native core. [send] takes the
/// core's request JSON (`method`, `url`, `headers`, `body`,
/// `headers_timeout_ms`, `idle_timeout_ms`, `no_subscription_on_403`) and
/// answers its result JSON (`ok`, `status`, `body`, `error_kind`:
/// `bad_key`|`network`|`http`|`no_subscription`|`timeout`|`aborted`|null,
/// `error_detail`). When [abort] completes the call is cancelled. Tests inject
/// a fake. The request carries the API key in its headers: never log it.
abstract class AgentTransport {
  Future<Map<String, dynamic>> send(
    Map<String, dynamic> request, {
    Future<void>? abort,
  });
}

/// The real transport: the core's `barechat_agent_http_start` job.
class CoreAgentTransport implements AgentTransport {
  const CoreAgentTransport();

  @override
  Future<Map<String, dynamic>> send(
    Map<String, dynamic> request, {
    Future<void>? abort,
  }) {
    final b = BareChatBackend();
    final backend = b.isInitialized ? b.backend : null;
    if (backend is! RustSdkBackend) {
      // No native core to make the call: the same failure as an unreachable host.
      return Future.value({
        'ok': false,
        'error_kind': 'network',
        'error_detail': 'no core',
      });
    }
    return backend.agentHttp(request, abort: abort);
  }
}

/// Minimal non-streaming client for the Anthropic Messages API and for
/// OpenAI-compatible chat endpoints (REQ-MISC-035). The [AgentTransport] is
/// injected so tests never touch the network. The key is passed per call and
/// is only ever placed in the auth header (`x-api-key` or `Bearer`).
class AgentClient {
  static const defaultModel = 'claude-sonnet-5-5';
  static final endpoint = Uri.parse('https://api.anthropic.com/v1/messages');

  final AgentTransport _transport;

  /// Selected provider, model and custom base. Mutable: the chat header and
  /// settings change them and the next request uses the new values.
  AgentProvider provider;
  String? _model;
  String? customBase;
  AgentEffort effort;

  /// The limit of one reply, in tokens. It counts the model's thinking too, so
  /// a reasoning model can use all of it before it writes a word: then the
  /// provider says `length` and [AgentErrorKind.outOfTokens] is thrown. The user
  /// sets it in the agent settings; [defaultMaxTokens] until then.
  int maxTokens;

  /// App version for the OpenCode Go `User-Agent` (`BareChat/<version>`).
  /// Set by the chat view from the package info; 'unknown' until then.
  String appVersion;

  /// Stable id of the current conversation, sent as `x-opencode-session` to
  /// OpenCode Go only. Kept by AgentStore; null means the header is omitted.
  String? sessionId;

  AgentClient(
    this._transport, {
    this.provider = AgentProvider.anthropic,
    String? model,
    this.customBase,
    this.effort = AgentEffort.auto,
    this.maxTokens = defaultMaxTokens,
    this.appVersion = 'unknown',
    this.sessionId,
    this.headersTimeout = defaultHeadersTimeout,
    this.idleTimeout = defaultIdleTimeout,
    this.promptCache = true,
    this.cacheTtl = AgentCacheTtl.oneHour,
  }) : _model = model;

  /// Ask the provider to cache the prompt prefix (Anthropic: `cache_control`
  /// breakpoints on the last tool and the end of the conversation; OpenRouter
  /// with an Anthropic model: one breakpoint on the last user turn). Providers
  /// with implicit prefix caching need nothing from the request, only a prefix
  /// that stays the same: the tools in one order, the history only appended to.
  final bool promptCache;

  /// Life of an Anthropic cache entry, see [AgentCacheTtl].
  final AgentCacheTtl cacheTtl;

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

  /// What the limit is until the user sets it. 1024 was too little: a thinking
  /// model spent it all on reasoning after a long tool result and answered
  /// nothing.
  static const defaultMaxTokens = 8192;

  /// What the settings accept: below the lower a reply is not worth asking for,
  /// above the upper a provider refuses the request.
  static const minMaxTokens = 256;
  static const maxMaxTokens = 65536;

  Future<String> send(String apiKey, List<AgentMessage> history) => run(
    apiKey,
    history,
  );

  /// Conversation with tools: when the model asks for a tool the client runs
  /// it (outward tools only after [confirm] returns true) and sends the
  /// result back, until the model answers with text. More than [maxRounds]
  /// tool rounds throws [AgentErrorKind.toolLoopCap]. [onUsage] gets the token
  /// counts of every request of the run, one call per request.
  Future<String> run(
    String apiKey,
    List<AgentMessage> history, {
    ToolRegistry? tools,
    Future<bool> Function(ToolConfirmation)? confirm,
    void Function(AgentMessage step)? onToolResult,
    void Function(AgentUsage usage)? onUsage,
    int maxRounds = maxToolRounds,
  }) async {
    final sw = Stopwatch()..start();
    final sid = sessionId;
    AgentLog.event('client', 'run_start', {
      'provider': provider.id,
      'wire': provider.wire.name,
      'model': model,
      'effort': effort.name,
      'max_tokens': maxTokens,
      'history': history.where((m) => !m.isError && m.role != 'tool').length,
      'tools': tools?.length ?? 0,
      'session': sid == null || sid.length < 8 ? sid : sid.substring(0, 8),
    });
    try {
      final text = provider.wire == AgentWire.openaiChat
          ? await _runOpenai(
              apiKey,
              history,
              tools: tools,
              confirm: confirm,
              onToolResult: onToolResult,
              onUsage: onUsage,
              maxRounds: maxRounds,
            )
          : await _runAnthropic(
              apiKey,
              history,
              tools: tools,
              confirm: confirm,
              onToolResult: onToolResult,
              onUsage: onUsage,
              maxRounds: maxRounds,
            );
      AgentLog.event('client', 'run_end', {
        'ms': sw.elapsedMilliseconds,
        'text_chars': text.length,
      });
      return text;
    } on AgentException catch (e) {
      AgentLog.error(
        'client',
        'run_failed',
        fields: {
          'kind': e.kind.name,
          'status': e.status,
          'ms': sw.elapsedMilliseconds,
        },
      );
      rethrow;
    } catch (e) {
      AgentLog.error(
        'client',
        'run_crashed',
        cause: e,
        fields: {'ms': sw.elapsedMilliseconds},
      );
      rethrow;
    }
  }

  /// Runs one tool call; returns the step: its text is what goes back to the
  /// model, [AgentMessage.refused] says it failed. Shared by both wires.
  Future<AgentMessage> _runTool(
    ToolRegistry tools,
    String name,
    Map<String, dynamic> args,
    Future<bool> Function(ToolConfirmation)? confirm,
  ) async {
    final sw = Stopwatch()..start();
    final argKeys = args.keys.toList()..sort();
    final tool = tools.byName(name);
    AgentMessage step(String result, {bool refused = false}) => AgentMessage(
      'tool',
      result,
      toolName: name,
      source: tool?.source,
      objectId: tool?.objectId(args, refused ? null : result),
      refused: refused,
    );
    try {
      final r = await _execute(tools, name, args, confirm);
      AgentLog.event('tool', 'ran', {
        'name': name,
        'args': argKeys,
        'ms': sw.elapsedMilliseconds,
        'result_chars': r.length,
      });
      return step(r);
    } on ToolError catch (e) {
      AgentLog.warn('tool', 'refused', {
        'name': name,
        'args': argKeys,
        'ms': sw.elapsedMilliseconds,
        // A hub error can quote what the hub holds.
        if (tool?.source != AgentToolSource.hub) 'reason': e.message,
      });
      return step(e.message, refused: true);
    } catch (e) {
      AgentLog.error(
        'tool',
        'crashed',
        cause: e,
        fields: {'name': name, 'args': argKeys, 'ms': sw.elapsedMilliseconds},
      );
      return step('tool failed', refused: true);
    }
  }

  Future<String> _runAnthropic(
    String apiKey,
    List<AgentMessage> history, {
    ToolRegistry? tools,
    Future<bool> Function(ToolConfirmation)? confirm,
    void Function(AgentMessage step)? onToolResult,
    void Function(AgentUsage usage)? onUsage,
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
      onUsage?.call(AgentUsage.fromAnthropic(body['usage']));
      final content = _blocks(body);
      final uses = [
        for (final b in content)
          if (b['type'] == 'tool_use') b,
      ];
      AgentLog.event('client', 'reply', {
        'round': round,
        'stop_reason': body['stop_reason'],
        'blocks': [for (final b in content) b['type']],
        'text_chars': _textOf(content).length,
        'tool_uses': uses.length,
        'usage': AgentLog.usageFields(body['usage']),
      });
      if (uses.isEmpty || !useTools) return _text(content, body['stop_reason']);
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
        final step = await _runTool(tools, name, args, confirm);
        onToolResult?.call(step);
        results.add({
          'type': 'tool_result',
          'tool_use_id': u['id'],
          'content': step.text,
          if (step.refused!) 'is_error': true,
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
    void Function(AgentMessage step)? onToolResult,
    void Function(AgentUsage usage)? onUsage,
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
      onUsage?.call(AgentUsage.fromOpenai(body['usage']));
      final Map message;
      final Object? finish;
      try {
        final choice = (body['choices'] as List).first as Map;
        message = choice['message'] as Map;
        finish = choice['finish_reason'];
      } catch (e) {
        AgentLog.error(
          'client',
          'reply_unreadable',
          cause: e,
          fields: {
            'round': round,
            'body_keys': body.keys.map((k) => '$k').toList()..sort(),
            'usage': AgentLog.usageFields(body['usage']),
          },
        );
        throw const AgentException(AgentErrorKind.emptyReply);
      }
      final calls = message['tool_calls'] is List
          ? [
              for (final c in message['tool_calls'] as List)
                if (c is Map) Map<String, dynamic>.from(c),
            ]
          : <Map<String, dynamic>>[];
      final text = message['content'] is String
          ? message['content'] as String
          : '';
      // Which fields the message has says whether the model thought and kept
      // it somewhere else (reasoning_content), without logging what it said.
      final replyFields = <String, Object?>{
        'round': round,
        'finish_reason': finish,
        'message_keys': message.keys.map((k) => '$k').toList()..sort(),
        'content_type': message['content'].runtimeType.toString(),
        'text_chars': text.length,
        'tool_calls': calls.length,
        'usage': AgentLog.usageFields(body['usage']),
      };
      AgentLog.event('client', 'reply', replyFields);
      if (calls.isEmpty || !useTools) {
        if (text.trim().isEmpty) {
          AgentLog.warn('client', 'reply_empty', replyFields);
          throw AgentException(
            finish == 'length'
                ? AgentErrorKind.outOfTokens
                : AgentErrorKind.emptyReply,
          );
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
        final step = await _runTool(tools, name, args, confirm);
        onToolResult?.call(step);
        messages.add({
          'role': 'tool',
          'tool_call_id': c['id'],
          'content': step.text,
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
      'POST',
      Uri.parse('$base/chat/completions'),
      headers: {
        'authorization': 'Bearer $apiKey',
        'content-type': 'application/json',
        ..._goHeaders(provider, session: true),
      },
      body: {
        'model': model,
        'max_tokens': maxTokens,
        'messages': _openRouterBreakpoint(messages),
        if (tools != null) 'tools': tools.toOpenAi(),
        ...effortFields(provider, effort),
      },
      provider: provider,
    );
  }

  /// OpenRouter passes `cache_control` through to an Anthropic model and caches
  /// nothing without it, unlike the providers with implicit prefix caching. One
  /// breakpoint on the last user turn covers the whole conversation before it;
  /// the tool rounds of the current turn come after it and are not cached.
  /// Any other route gets the messages as they are.
  List<Map<String, dynamic>> _openRouterBreakpoint(
    List<Map<String, dynamic>> messages,
  ) {
    if (!promptCache ||
        provider != AgentProvider.openrouter ||
        !model.startsWith('anthropic/')) {
      return messages;
    }
    final i = messages.lastIndexWhere(
      (m) => m['role'] == 'user' && m['content'] is String,
    );
    if (i < 0) return messages;
    return [
      ...messages.sublist(0, i),
      {
        'role': 'user',
        'content': [
          {
            'type': 'text',
            'text': messages[i]['content'],
            'cache_control': const {'type': 'ephemeral'},
          },
        ],
      },
      ...messages.sublist(i + 1),
    ];
  }

  /// The tool list of an Anthropic request with a breakpoint on its last tool:
  /// everything up to and including it is one cached prefix shared by every
  /// conversation that uses the same tools.
  List<Map<String, dynamic>> _toolsWithBreakpoint(
    List<Map<String, dynamic>> tools,
  ) {
    if (!promptCache || tools.isEmpty) return tools;
    return [
      ...tools.sublist(0, tools.length - 1),
      {...tools.last, 'cache_control': cacheTtl.control},
    ];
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
      'GET',
      Uri.parse('$base/models'),
      headers: {
        'authorization': 'Bearer $key',
        ..._goHeaders(provider, session: false),
      },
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
      AgentLog.event('tool', 'confirm_outward', {'name': name, 'allowed': ok});
      if (!ok) return 'declined by user';
    }
    // A tool that reads other people's messages asks the user first, per chat.
    final ask = await tool.consent(args);
    if (ask != null) {
      final ok = confirm != null && await confirm(ask);
      AgentLog.event('tool', 'confirm_read', {'name': name, 'allowed': ok});
      if (!ok) return ask.declinedText ?? 'declined by user';
      await ask.onApproved?.call();
    }
    return tool.run(args);
  }

  Future<Map> _post(
    String apiKey,
    List<Map<String, dynamic>> messages,
    ToolRegistry? tools,
  ) => _call(
    'POST',
    endpoint,
    headers: {
      'x-api-key': apiKey,
      'anthropic-version': '2023-06-01',
      'content-type': 'application/json',
    },
    body: {
      'model': model,
      'max_tokens': maxTokens,
      // Automatic caching: the breakpoint sits on the last block of the
      // conversation and moves forward with it, so each turn writes only
      // what is new and reads the rest.
      if (promptCache) 'cache_control': cacheTtl.control,
      'messages': messages,
      if (tools != null) 'tools': _toolsWithBreakpoint(tools.toApi()),
      ...effortFields(provider, effort),
    },
  );

  /// Makes one provider request through the core ([AgentTransport]) and maps
  /// its answer; never carries key or body. The core waits at most
  /// [headersTimeout] for the headers and [idleTimeout] between body chunks,
  /// aborts on expiry and classifies the failure (no retry): a timeout, an
  /// abort and a connection failure are all [AgentErrorKind.network]. A 403
  /// from [provider] openCodeGo is sent as `no_subscription_on_403` and comes
  /// back as `no_subscription`.
  Future<Map> _call(
    String method,
    Uri url, {
    required Map<String, String> headers,
    Map<String, dynamic>? body,
    AgentProvider? provider,
  }) async {
    final Map<String, dynamic> res;
    final sw = Stopwatch()..start();
    final target = '${url.host}${url.path}';
    try {
      res = await _transport.send({
        'method': method,
        'url': url.toString(),
        'headers': headers,
        'body': body,
        'headers_timeout_ms': headersTimeout.inMilliseconds,
        'idle_timeout_ms': idleTimeout.inMilliseconds,
        'no_subscription_on_403': provider == AgentProvider.openCodeGo,
      });
    } catch (e) {
      AgentLog.error(
        'client',
        'transport_failed',
        cause: e,
        fields: {
          'method': method,
          'target': target,
          'ms': sw.elapsedMilliseconds,
        },
      );
      throw const AgentException(AgentErrorKind.network);
    }
    final status = res['status'] is num ? (res['status'] as num).toInt() : null;
    AgentLog.event('client', 'http', {
      'method': method,
      'target': target,
      'status': status,
      'ok': res['ok'],
      'error_kind': res['error_kind'],
      'ms': sw.elapsedMilliseconds,
      'body_type': res['body'].runtimeType.toString(),
    });
    switch (res['error_kind']) {
      case null:
        break;
      case 'bad_key':
        throw AgentException(AgentErrorKind.badKey, status);
      case 'no_subscription':
        throw AgentException(AgentErrorKind.noSubscription, status);
      case 'http':
        throw AgentException(AgentErrorKind.http, status);
      default: // network, timeout, aborted
        throw const AgentException(AgentErrorKind.network);
    }
    final body0 = res['body'];
    if (res['ok'] != true || body0 is! Map) {
      throw const AgentException(AgentErrorKind.emptyReply);
    }
    return body0;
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

  static String _textOf(List<Map<String, dynamic>> content) => content
      .where((b) => b['type'] == 'text')
      .map((b) => b['text']?.toString() ?? '')
      .join();

  String _text(List<Map<String, dynamic>> content, Object? stopReason) {
    final text = _textOf(content);
    if (text.trim().isEmpty) {
      throw AgentException(
        stopReason == 'max_tokens'
            ? AgentErrorKind.outOfTokens
            : AgentErrorKind.emptyReply,
      );
    }
    return text;
  }
}
