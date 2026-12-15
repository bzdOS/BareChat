// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AGENT_PROVIDER
// purpose: Presets of the LLM providers the in-app agent can talk to (REQ-MISC-035): id, name, wire protocol, base URL, default model.
// intent: One table drives the client, the store keys and the settings UI, so adding a provider is one entry.
// END_AGENT_PROVIDER

/// Wire format a provider speaks.
enum AgentWire { anthropicMessages, openaiChat }

/// purpose: One LLM provider preset.
/// input: id (stable storage id), title, wire, baseUrl (null for custom), defaultModel (null = user must choose), listsModels.
/// output: const value.
/// sideEffects: none.
enum AgentProvider {
  anthropic(
    'anthropic',
    'Anthropic',
    AgentWire.anthropicMessages,
    'https://api.anthropic.com/v1/messages',
    'claude-sonnet-5-5',
    false,
  ),
  openrouter(
    'openrouter',
    'OpenRouter',
    AgentWire.openaiChat,
    'https://openrouter.ai/api/v1',
    null,
    true,
  ),
  opencode(
    'opencode',
    'OpenCode Zen',
    AgentWire.openaiChat,
    'https://opencode.ai/zen/v1',
    null,
    true,
  ),
  openCodeGo(
    'opencode_go',
    'OpenCode Go',
    AgentWire.openaiChat,
    'https://opencode.ai/inference/go/openai/v1',
    null,
    true,
  ),
  commandcode(
    'commandcode',
    'Command Code',
    AgentWire.openaiChat,
    'https://api.commandcode.ai/provider/v1',
    null,
    true,
  ),
  zai(
    'zai',
    'Z.ai',
    AgentWire.openaiChat,
    'https://api.z.ai/api/paas/v4',
    null,
    true,
  ),
  zaiCoding(
    'zai_coding',
    'Z.ai Coding Plan',
    AgentWire.openaiChat,
    'https://api.z.ai/api/coding/paas/v4',
    null,
    true,
  ),
  custom(
    'custom',
    'Custom (OpenAI-compatible)',
    AgentWire.openaiChat,
    null,
    null,
    true,
  );

  final String id;
  final String title;
  final AgentWire wire;

  /// Fixed endpoint (Anthropic: the full messages URL) or API base for
  /// openaiChat; null for [custom].
  final String? baseUrl;
  final String? defaultModel;
  final bool listsModels;

  const AgentProvider(
    this.id,
    this.title,
    this.wire,
    this.baseUrl,
    this.defaultModel,
    this.listsModels,
  );

  bool get isCustom => this == AgentProvider.custom;

  /// Secure-storage name of this provider's API key. Anthropic keeps the
  /// original name so keys saved before multi-provider support still work.
  String get keyName =>
      this == AgentProvider.anthropic
          ? 'agent_api_key_v1'
          : 'agent_api_key_${id}_v1';

  /// purpose: Find a preset by its stored id.
  /// input: id: String? - stored provider id.
  /// output: AgentProvider - the match, anthropic when unknown or null.
  /// sideEffects: none.
  static AgentProvider byId(String? id) => AgentProvider.values.firstWhere(
    (p) => p.id == id,
    orElse: () => AgentProvider.anthropic,
  );
}

/// purpose: Tell whether a provider marks a model id as free, by name only.
/// input: provider; id: String - model id from the provider's list.
/// output: bool - true for OpenRouter ids ending ":free" and OpenCode Zen ids ending "-free" (case-insensitive); always false for the others. OpenCode Go is false on purpose: its list already drops "-free" ids (they are not part of the Go plan).
/// sideEffects: none.
bool isFreeModel(AgentProvider provider, String id) {
  final l = id.toLowerCase();
  return switch (provider) {
    AgentProvider.openrouter => l.endsWith(':free'),
    AgentProvider.opencode => l.endsWith('-free'),
    _ => false,
  };
}

/// Models offered for Anthropic, which has no key-less list call here.
const anthropicModels = [
  'claude-opus-5-5',
  'claude-sonnet-5-5',
  'claude-haiku-5-5',
  'claude-fable-5-2',
];

bool _isLoopbackHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' || h == '::1') return true;
  return RegExp(r'^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$').hasMatch(h) &&
      h.split('.').every((o) => int.parse(o) <= 255);
}

/// purpose: Normalise and validate a user-entered custom base URL.
/// input: raw: String - text from the settings field.
/// output: String? - the URL without trailing slashes, or null when invalid. https is required, except plain http is accepted when the host is loopback (127.x.x.x, ::1, localhost), which is what local model servers (Ollama, LM Studio, llama.cpp) use.
/// sideEffects: none.
String? normalizeCustomBase(String raw) {
  final t = raw.trim().replaceAll(RegExp(r'/+$'), '');
  final u = Uri.tryParse(t);
  if (u == null || u.host.isEmpty) return null;
  final okScheme = u.scheme == 'https' || (u.scheme == 'http' && _isLoopbackHost(u.host));
  if (!okScheme) return null;
  if (u.hasQuery || u.hasFragment) return null;
  return t;
}

/// purpose: Resolve the openaiChat base URL of a provider.
/// input: provider; customBase: user URL, only used for custom.
/// output: String? - base URL without trailing slash, null when unusable (custom without valid URL, or Anthropic).
/// sideEffects: none.
String? openaiBase(AgentProvider provider, String? customBase) {
  if (provider.wire != AgentWire.openaiChat) return null;
  if (provider.isCustom) {
    return customBase == null ? null : normalizeCustomBase(customBase);
  }
  return provider.baseUrl;
}

/// Reasoning effort chosen by the user (REQ-MISC-036). [auto] omits every
/// effort-related field from the request.
enum AgentEffort { auto, low, medium, high, xhigh, max }

/// purpose: Read a stored effort name.
/// input: name: String? - enum name from preferences.
/// output: AgentEffort - the match, auto when unknown or null.
/// sideEffects: none.
AgentEffort effortByName(String? name) => AgentEffort.values.firstWhere(
  (e) => e.name == name,
  orElse: () => AgentEffort.auto,
);

/// purpose: Provider-specific request-body fields for a reasoning effort.
/// input: provider; effort.
/// output: Map to merge into the request body; empty for auto.
/// sideEffects: none.
Map<String, dynamic> effortFields(AgentProvider provider, AgentEffort effort) {
  if (effort == AgentEffort.auto) return const {};
  final three = switch (effort) {
    AgentEffort.low => 'low',
    AgentEffort.medium => 'medium',
    _ => 'high',
  };
  switch (provider) {
    case AgentProvider.anthropic:
      return {
        'output_config': {'effort': effort.name},
      };
    case AgentProvider.openrouter:
      return {
        'reasoning': {'effort': three},
      };
    case AgentProvider.zai:
    case AgentProvider.zaiCoding:
      return {
        'thinking': {'type': effort == AgentEffort.low ? 'disabled' : 'enabled'},
      };
    case AgentProvider.opencode:
    case AgentProvider.openCodeGo:
    case AgentProvider.commandcode:
    case AgentProvider.custom:
      return {'reasoning_effort': three};
  }
}
