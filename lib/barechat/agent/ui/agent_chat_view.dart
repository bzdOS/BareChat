// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/hub/hub_agent_tools.dart';
import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/hub/hub_failure.dart';
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/agent/mcp/mcp_page.dart';
import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_no_model_bar.dart';
import 'package:barechat/barechat/agent/ui/agent_step_row.dart';
import 'package:barechat/barechat/agent/ui/model_picker.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/domain/room_access.dart';
import 'package:barechat/barechat/agent/domain/room_tools.dart';
import 'package:barechat/barechat/agent/agent_chat_sources.dart';
import 'package:barechat/barechat/agent/reminders_runtime.dart';
import 'package:barechat/barechat/agent/domain/shown_text.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart' show BCRoom;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatIds, AgentChatKeys;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bubble_shape.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart' show BCInputBar;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Small dedicated chat view for the on-device agent contact. It is not a
/// Matrix room. Only the send_message_to_contact tool posts to a room, and
/// only after the user confirmed it in this chat.
/// A token count for the usage line: 950 stays 950, 12400 reads 12.4k.
String agentTokensLabel(int n) {
  if (n < 1000) return '$n';
  final k = (n / 1000).toStringAsFixed(1);
  return '${k.endsWith('.0') ? k.substring(0, k.length - 2) : k}k';
}

class AgentChatView extends StatefulWidget {
  final AgentClient? client;
  final AgentStore? store;

  /// Tools the agent may call. Defaults to reminders and sending into the
  /// user's rooms through the real backend.
  final ToolRegistry? tools;

  /// Extra tools added to the built-in ones (hubd's MCP tools on desktop).
  /// Loaded once, when the chat opens, bounded by [extraToolsTimeout]; a
  /// failure or timeout means no extra tools. Ignored when [tools] is given.
  final Future<List<AgentTool>> Function()? extraTools;

  /// The conversation to open. Null is a new one: it exists in the chat list
  /// from its first message on, not before.
  final String? conversationId;

  /// Set by a host that shows this chat in a pane or as a page of its own (the
  /// shell without an account): the back arrow calls it. Null leaves the
  /// navigator's own back arrow, as for a chat pushed over the list.
  final VoidCallback? onClose;

  /// Set by the same hosts: opens a new conversation where this one is shown.
  /// Null replaces this page with a new chat.
  final VoidCallback? onNewChat;
  static const extraToolsTimeout = Duration(seconds: 5);
  const AgentChatView({
    super.key,
    this.client,
    this.store,
    this.tools,
    this.extraTools,
    this.conversationId,
    this.onClose,
    this.onNewChat,
  });

  @override
  State<AgentChatView> createState() => _AgentChatViewState();
}

class _AgentChatViewState extends State<AgentChatView>
    with WidgetsBindingObserver {
  /// The conversation could not be read or written; said above the input.
  bool _unavailable = false;

  /// Its messages were never read, so nothing may be sent into it yet.
  bool _notRead = false;

  /// The key of the records is lost: the user may start over.
  bool _keyLost = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_unavailable || _busy) return;
    if (_notRead) {
      _loadConversation();
    } else {
      _saveConversation();
    }
  }

  // The account the agent's tools were offered under is the one they send as.
  final BareChatBackend _facade = BareChatBackend.screen();
  late final AgentStore _store = widget.store ?? AgentStore.instance;
  late final AgentClient _client =
      widget.client ?? AgentClient(const CoreAgentTransport());
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  List<AgentMessage> _messages = [];
  bool _busy = false;

  /// Stable id of this conversation: its row in the chat list and its messages.
  late final String _conversationId =
      widget.conversationId ?? AgentStore.newId();

  /// The id the provider sees; Clear starts a new one.
  String _session = AgentStore.newId();

  /// Tokens of the last answer: what the model read, how much of it the
  /// provider already had in its cache, what it wrote. Shown under the chat so
  /// a prompt that stopped hitting the cache is seen, not paid for quietly.
  AgentUsage _usage = AgentUsage.none;
  ToolConfirmation? _pending;
  Completer<bool>? _decision;
  // Extra tools start loading when the chat opens; the send waits for them at
  // most [AgentChatView.extraToolsTimeout] (the timer starts only at the send).
  Future<List<AgentTool>>? _extraLoad;
  ToolRegistry? _registry;

  /// Whether a Matrix account was signed in when [_registry] was built: the
  /// tools differ, so a registry built in the other state is not reused.
  bool? _registrySignedIn;
  // Hub tools once loaded.
  List<AgentTool> _hubTools = const [];

  AgentTool? get _hubTool => findHubTool(_hubTools, HubToolNames.taskAdd);

  Future<void> _hubTaskFrom(AgentMessage m) async {
    final tool = _hubTool;
    if (tool == null) return;
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    String msg;
    String? details;
    try {
      msg = l10n.agentHubTaskCreated(await addHubTask(tool, m.text));
    } catch (e) {
      final cause = e is HubToolError ? e.cause : null;
      details = cause?.message ?? (e is ToolError ? e.message : '$e');
      HubCore.journal('hub_task_failed', HubError(details, kind: cause?.kind));
      msg = l10n.agentHubTaskFailed(
        cause == null
            ? l10n.hubFailOther
            : hubFailureText(l10n, cause.kind, cause.message),
      );
    }
    messenger.showSnackBar(_hubTaskNotice(l10n, msg, details));
  }

  // START_AGENT_CHAT_HUB_NOTICE
  /// purpose: what came of the hub task; a failure keeps the core's words
  ///   behind a button.
  SnackBar _hubTaskNotice(L10n l10n, String msg, String? details) => SnackBar(
    content: details == null
        ? Text(msg)
        : Row(
            children: [
              Expanded(
                child: withSemanticsId(AgentChatIds.agentHubTaskError, Text(msg)),
              ),
              withSemanticsId(
                AgentChatIds.agentHubTaskDetails,
                TextButton(
                  onPressed: () {
                    if (mounted) showHubDetails(context, details);
                  },
                  child: Text(l10n.hubDetails),
                ),
              ),
            ],
          ),
  );
  // END_AGENT_CHAT_HUB_NOTICE

  Future<List<AgentTool>> _startExtra() async {
    final load = widget.extraTools ?? HubAgentTools.instance.load;
    try {
      return await load();
    } catch (e) {
      AgentLog.error('AgentChatView', 'extra_tools_unavailable', cause: e);
      return const [];
    }
  }

  Future<ToolRegistry> _loadTools() async {
    final given = widget.tools;
    if (given != null) return given;
    final signedIn = BareChatBackend().isLoggedIn;
    final done = _registry;
    if (done != null && _registrySignedIn == signedIn) return done;
    var extra = <AgentTool>[];
    try {
      extra = await (_extraLoad ??= _startExtra()).timeout(
        AgentChatView.extraToolsTimeout,
      );
    } catch (e) {
      AgentLog.error('AgentChatView', 'extra_tools_unavailable', cause: e);
      return ToolRegistry(_defaultTools(signedIn));
    }
    _registrySignedIn = signedIn;
    return _registry = ToolRegistry([..._defaultTools(signedIn), ...extra]);
  }

  /// The built-in tools. Without a signed-in Matrix account the agent has no
  /// rooms to search and nobody to send to, so those two are not offered
  /// (offering them would only give the model calls that always fail); the
  /// room list and the reader stay, for the user's conversations with the agent,
  /// and the room list says why the Matrix chats are missing.
  List<AgentTool> _defaultTools(bool signedIn) {
    final chats = AgentChatSources(
      store: _store,
      currentConversation: _conversationId,
    );
    final access = AgentRoomAccess.instance;
    final tools = <AgentTool>[
      CurrentTimeTool(),
      CreateReminderTool(
        AgentReminders.instance.store,
        AgentReminders.instance.scheduler,
      ),
      ListRemindersTool(AgentReminders.instance.store),
      CancelReminderTool(
        AgentReminders.instance.store,
        AgentReminders.instance.scheduler,
      ),
      ListRoomsTool(
        chats.rooms,
        agentChats: chats.agentChats,
        access: access,
        matrixSignedIn: () => chats.signedIn,
      ),
      ReadRoomTool(
        read: chats.readPage,
        roomName: chats.roomName,
        access: access,
      ),
      if (signedIn) ...[
        SearchMessagesTool(
          search: chats.search,
          roomName: chats.roomName,
          access: access,
        ),
        SendMessageToContactTool(
          roomName: (id) {
            try {
              return BareChatBackend().rooms
                  .where((r) => r.id == id)
                  .map((r) => r.displayName)
                  .firstOrNull;
            } catch (_) {
              return null;
            }
          },
          sender: (id, text) async {
            await _facade.sendTextMessage(id, text);
          },
        ),
      ],
    ];
    AgentLog.event('AgentChatView', 'tools_built', {
      'matrix_signed_in': signedIn,
      'tools': [for (final t in tools) t.name],
    });
    return tools;
  }

  /// Who the room of [c] is: its address, and a warning when another room
  /// reads the same. Nothing for a request that is not about one room.
  List<Widget> _recipientLines(
    L10n l10n,
    ThemeData theme,
    ToolConfirmation c,
  ) {
    final id = c.roomId;
    if (id == null) return const [];
    var rooms = const <BCRoom>[];
    try {
      rooms = BareChatBackend().rooms;
    } catch (_) {}
    final alias = rooms.where((r) => r.id == id).firstOrNull?.canonicalAlias;
    final read = plainName(c.room).toLowerCase();
    final shared = rooms.any(
      (r) => r.id != id && plainName(r.displayName).toLowerCase() == read,
    );
    final address = alias == null || alias.isEmpty
        ? id
        : '${plainName(alias)} ($id)';
    return [
      const SizedBox(height: 2),
      withSemanticsId(
        AgentChatIds.agentConfirmAddress,
        Text(
          l10n.agentConfirmAddress(plainName(address)),
          key: AgentChatKeys.agentConfirmAddress,
          style: theme.textTheme.bodySmall,
        ),
      ),
      if (shared)
        withSemanticsId(
          AgentChatIds.agentConfirmSameName,
          Text(
            l10n.agentConfirmSameName,
            key: AgentChatKeys.agentConfirmSameName,
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ),
    ];
  }

  Future<bool> _confirm(ToolConfirmation c) {
    final done = Completer<bool>();
    setState(() {
      _pending = c;
      _decision = done;
    });
    return done.future;
  }

  void _decide(bool ok) {
    final d = _decision;
    setState(() {
      _pending = null;
      _decision = null;
    });
    d?.complete(ok);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _client.sessionId = _session;
    _loadConversation();
    // Start the extra tools now so the first send does not wait for them.
    if (widget.tools == null) {
      _extraLoad = _startExtra();
      _extraLoad!.then((t) {
        if (mounted) setState(() => _hubTools = t);
      });
    }
    // Version for the OpenCode Go User-Agent; never awaited by a send.
    PlatformInfos.getVersion().then((v) => _client.appVersion = v);
    _store.loadEffort().then((e) {
      // auto (nothing saved) keeps the client as constructed.
      if (e != AgentEffort.auto && mounted) setState(() => _client.effort = e);
    });
  }

  /// REQ-MISC-038: the choice belongs to this conversation; a chat with none
  /// of its own starts from the saved default (REQ-MISC-036), and nothing
  /// saved leaves the client as constructed (anthropic + default model).
  Future<void> _loadConversation() async {
    try {
      // Asked for a new chat too: it says at once that nothing can be kept.
      final c = await _store.conversation(_conversationId);
      if (widget.conversationId != null) {
        final h = await _store.loadConversationHistory(_conversationId);
        if (c != null) _session = c.session;
        if (mounted) setState(() => _messages = h);
      }
      _available(true);
    } catch (e) {
      AgentLog.error('AgentChatView', 'conversation_not_loaded', cause: e);
      if (e is RecordsUnavailableException) {
        _notRead = widget.conversationId != null;
        _available(false, keyLost: e.keyLost);
      }
    }
    _client.sessionId = _session;
    await _loadSelection();
  }

  Future<void> _loadSelection() async {
    final id = _session;
    final sel = await _store.loadChatSelection(id);
    final p = sel.provider;
    if (p == null || !mounted) return;
    setState(() {
      _client.provider = p;
      _client.model = sel.model;
      _client.customBase = sel.customBase;
    });
  }

  Future<void> _saveChoice() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ok = await _store.saveChatSelection(
      _session,
      _client.provider,
      _client.model,
      _client.customBase,
    );
    if (!ok) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l10n.agentSelectionSaveFailed)));
    }
  }

  /// Header chip: pick the provider and model of this chat. The model list
  /// comes from the provider when a key exists; manual entry is always offered
  /// (with the reason when the list could not be loaded).
  Future<void> _pickModel() async {
    final provider = _client.provider;
    String? note;
    Future<List<String>> Function()? load;
    final needKey = L10n.of(context).agentModelNeedKey;
    final key = await _store.readKey(provider, _client.customBase);
    if (key == null && provider.wire != AgentWire.anthropicMessages) {
      note = needKey;
    } else {
      final base = _client.customBase;
      load = () => _client.listModels(provider, key ?? '', customBase: base);
    }
    if (!mounted) return;
    final noKey = <AgentProvider>{};
    for (final p in AgentProvider.values) {
      if (!await _store.hasKey(p)) noKey.add(p);
    }
    if (!mounted) return;
    AgentProvider? switchTo;
    final picked = await showAgentModelPicker(
      context,
      load: load,
      current: _client.model,
      note: note,
      effort: _client.effort,
      onEffort: (e) {
        final was = _client.effort;
        setState(() => _client.effort = e);
        _store.saveEffort(e).then((ok) {
          if (!ok && mounted) {
            if (_client.effort == e) setState(() => _client.effort = was);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(L10n.of(context).agentSelectionSaveFailed)),
            );
          }
        });
      },
      provider: provider,
      noKey: noKey,
      onProvider: (p) => switchTo = p,
    );
    if (!mounted) return;
    final next = switchTo;
    if (next != null) {
      setState(() {
        _client.provider = next;
        _client.model = next.defaultModel;
      });
      await _saveChoice();
      if (mounted) await _pickModel();
      return;
    }
    if (picked == null) return;
    setState(() => _client.model = picked);
    await _saveChoice();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// The agent's answer carries the reply id and its error text the error id
  /// (the stand scenarios find them by id, then compare the text); the user's
  /// own bubble carries the user-message id.
  // The bubble text carries an explicit accessible label: on Windows the MSAA proxy gives the
  // scenario nothing but the name, and a SelectableText exposes its text as a value only.
  Widget _tagged(AgentMessage m, Widget text) {
    final id = m.isError
        ? AgentChatIds.agentError
        : m.role == 'assistant'
            ? AgentChatIds.agentReply
            : AgentChatIds.agentUserMessage;
    final key = m.isError
        ? AgentChatKeys.agentError
        : m.role == 'assistant'
            ? AgentChatKeys.agentReply
            : AgentChatKeys.agentUserMessage;
    return withSemanticsId(
      id,
      KeyedSubtree(
        key: key,
        child: Semantics(label: m.text, child: ExcludeSemantics(child: text)),
      ),
    );
  }

  String _errorText(L10n l10n, AgentException e) => switch (e.kind) {
    AgentErrorKind.badKey => l10n.agentErrorBadKey,
    AgentErrorKind.network => l10n.agentErrorNetwork,
    AgentErrorKind.http => l10n.agentErrorHttp(e.status ?? 0),
    AgentErrorKind.emptyReply => l10n.agentErrorEmpty,
    AgentErrorKind.outOfTokens => l10n.agentErrorOutOfTokens(_client.maxTokens),
    AgentErrorKind.toolLoopCap => l10n.agentErrorToolLoop,
    AgentErrorKind.noSubscription => l10n.agentErrorNoSubscription,
  };

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _busy || _notRead) return;
    final l10n = L10n.of(context);
    // START_AGENT_EMPTY_MODEL_PICK
    // purpose: Resolve an empty model before the first send (REQ-MISC-035/036).
    // intent: Providers without a default model must not reach send with model='';
    //   open the picker (search/filter + manual id) so the user can choose or type.
    //   Saving the key is never blocked; the guard remains resolvable here.
    // END_AGENT_EMPTY_MODEL_PICK
    if (_client.model.isEmpty) {
      await _pickModel();
      if (!mounted || _client.model.isEmpty) return;
    }
    _controller.clear();
    setState(() {
      _messages = [..._messages, AgentMessage('user', text)];
      _busy = true;
    });
    // Each message is on disk as it comes: what was said outlives a process
    // that ends while the answer is on its way.
    await _saveConversation();
    final key = await _store.readKey(_client.provider, _client.customBase);
    _client.sessionId = _session;
    // The limit is read at the send: the user may have changed it in the
    // settings while this chat was open.
    _client.maxTokens = await _store.loadMaxTokens();
    AgentMessage reply;
    var usage = AgentUsage.none;
    if (!_client.isConfigured) {
      reply = AgentMessage(
        'assistant',
        _client.model.isEmpty ? l10n.agentNoModel : l10n.agentCustomBaseInvalid,
        isError: true,
      );
    } else if (key == null) {
      final elsewhere = await _store.hasKey(_client.provider);
      reply = AgentMessage(
        'assistant',
        elsewhere ? l10n.agentKeyOtherAddress : l10n.agentNoKey,
        isError: true,
      );
    } else {
      try {
        reply = AgentMessage(
          'assistant',
          await _client.run(
            key,
            _messages,
            tools: await _loadTools(),
            confirm: _confirm,
            onUsage: (u) => usage += u,
            onToolResult: (step) {
              if (mounted) {
                setState(() => _messages = [..._messages, step]);
                _saveConversation();
              }
            },
          ),
        );
      } on AgentException catch (e) {
        reply = AgentMessage('assistant', _errorText(l10n, e), isError: true);
      } catch (_) {
        reply = AgentMessage(
          'assistant',
          l10n.agentErrorNetwork,
          isError: true,
        );
      }
    }
    // The answer is shown once it is on disk. Leaving the chat while it
    // answers does not lose the exchange.
    final answered = [..._messages, reply];
    await _saveConversation(answered);
    if (mounted) {
      setState(() {
        _messages = answered;
        _busy = false;
        _usage = usage;
      });
    } else {
      _messages = answered;
    }
  }

  Future<void> _saveConversation([List<AgentMessage>? messages]) async {
    try {
      await _store.saveConversation(
        _conversationId,
        _session,
        messages ?? _messages,
      );
      _available(true);
    } catch (e) {
      AgentLog.error('AgentChatView', 'conversation_not_saved', cause: e);
      if (e is RecordsUnavailableException) {
        _available(false, keyLost: e.keyLost);
      }
    }
  }

  void _available(bool yes, {bool keyLost = false}) {
    if (yes) _notRead = false;
    if (mounted && (_unavailable == yes || _keyLost != keyLost)) {
      setState(() {
        _unavailable = !yes;
        _keyLost = keyLost;
      });
    }
  }

  // START_AGENT_CHAT_START_OVER
  /// purpose: after a confirmation that the old conversations will not open,
  ///   go on with empty records.
  Future<void> _startOver() async {
    final l10n = L10n.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.agentStartOverTitle),
        content: Text(l10n.agentStartOverBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          withSemanticsId(
            AgentChatIds.agentStartOverConfirm,
            TextButton(
              key: AgentChatKeys.agentStartOverConfirm,
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.agentStartOver),
            ),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    try {
      await _store.startOver();
    } catch (e) {
      AgentLog.error('AgentChatView', 'not_started_over', cause: e);
    }
    if (!mounted) return;
    // Reads what is there now; what was typed into this chat stays in it.
    if (_notRead) {
      await _loadConversation();
    } else {
      await _saveConversation();
    }
  }

  // END_AGENT_CHAT_START_OVER

  /// A new chat in place of this one; this one stays in the chat list.
  void _newChat() {
    final host = widget.onNewChat;
    if (host != null) {
      host();
      return;
    }
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => AgentChatView(
          client: widget.client,
          store: widget.store,
          tools: widget.tools,
          extraTools: widget.extraTools,
        ),
      ),
    );
  }

  /// Empties this chat: its row goes from the list (a conversation with
  /// nothing in it is not kept) and the provider gets a new session.
  Future<void> _clear() async {
    setState(() {
      _messages = [];
      _usage = AgentUsage.none;
    });
    _session = AgentStore.newId();
    _client.sessionId = _session;
    await _saveConversation();
    // The cleared chat keeps the provider and model the user was using.
    if (mounted) await _saveChoice();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: widget.onClose == null
            ? null
            : withSemanticsIdAndTooltip(
                AgentChatIds.agentBack,
                l10n.back,
                IconButton(
                  key: AgentChatKeys.agentBack,
                  tooltip: l10n.back,
                  icon: const BCIcon(BCIcons.arrowL),
                  onPressed: widget.onClose,
                ),
              ),
        // The header of a room: the avatar, the name, and under it the line
        // that says more (here the model, which a tap changes).
        title: Row(
          children: [
            const CircleAvatar(
              radius: 18,
              child: BCIcon(BCIcons.bot, size: 18),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.agentName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  withSemanticsId(AgentChatIds.agentModelChip, InkWell(
                    key: AgentChatKeys.agentModelChip,
                    onTap: _pickModel,
                    child: Text(
                      '${_client.provider.title} · ${_client.model.isEmpty ? l10n.agentModelNotSet : _client.model}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  )),
                ],
              ),
            ),
          ],
        ),
        actions: [
          withSemanticsIdAndTooltip(AgentChatIds.agentHubOverview, l10n.agentHubOverviewTitle, IconButton(
              key: AgentChatKeys.agentHubOverview,
              tooltip: l10n.agentHubOverviewTitle,
              icon: const BCIcon(BCIcons.network),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const HubOverviewPage()),
              ),
            )),
          if (PlatformInfos.isDesktop)
            withSemanticsIdAndTooltip(AgentChatIds.agentMcp, l10n.agentMcpTitle, IconButton(
              key: AgentChatKeys.agentMcp,
              tooltip: l10n.agentMcpTitle,
              icon: const Icon(Icons.extension_outlined),
              onPressed: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const McpPage())),
            )),
          if (_messages.isNotEmpty)
            withSemanticsIdAndTooltip(AgentChatIds.agentNewChat, l10n.agentNewChat, IconButton(
              key: AgentChatKeys.agentNewChat,
              tooltip: l10n.agentNewChat,
              icon: const BCIcon(BCIcons.pencil),
              onPressed: _busy ? null : _newChat,
            )),
          withSemanticsIdAndTooltip(AgentChatIds.agentClear, l10n.agentClearChat, IconButton(
            key: AgentChatKeys.agentClear,
            tooltip: l10n.agentClearChat,
            icon: const BCIcon(BCIcons.trash),
            onPressed: _messages.isEmpty ? null : _clear,
          )),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          withSemanticsId(AgentChatIds.agentEmptyChat, Text(l10n.agentEmptyChat)),
                          // Without an account the chats of Matrix are out of the
                          // agent's reach; said once, where a new chat begins.
                          if (!BareChatBackend().isLoggedIn) ...[
                            const SizedBox(height: 12),
                            withSemanticsId(
                              AgentChatIds.agentSignedOutNote,
                              Text(
                                l10n.agentSignedOutNote,
                                key: AgentChatKeys.agentSignedOutNote,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                  addAutomaticKeepAlives: false,
                    reverse: true,
                    padding: const EdgeInsets.all(12),
                    itemCount: _messages.length,
                    itemBuilder: (_, i) {
                      final m = _messages[_messages.length - 1 - i];
                      final mine = m.role == 'user';
                      final p = BCPalette.of(context);
                      if (m.role == 'tool') {
                        return AgentStepRow(
                          step: _messages
                              .take(_messages.length - 1 - i)
                              .where((e) => e.role == 'tool')
                              .length,
                          objectId: m.objectId,
                          toolName: m.toolName ?? '',
                          // A hub step read back has no text.
                          text: m.text,
                          refused: m.refused,
                        );
                      }
                      return Align(
                        alignment: mine
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 3),
                          padding: EdgeInsets.all(bubbleInset()),
                          constraints: BoxConstraints(maxWidth: bubbleMaxWidth(context)),
                          decoration: BoxDecoration(
                            color: m.isError
                                ? p.redSoft
                                : mine
                                ? p.accSoft
                                : p.sur,
                            border: mine || m.isError
                                ? null
                                : Border.all(color: p.bd),
                            borderRadius: bubbleCorners(),
                            boxShadow: bubbleShadow,
                          ),
                          child: m.role == 'assistant' && !m.isError && _hubTool != null
                              ? Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _tagged(m, SelectableText(
                                      m.text,
                                      style: TextStyle(color: p.ink),
                                    )),
                                    withSemanticsId(AgentChatIds.agentHubTask, FilledButton.icon(
                                      key: AgentChatKeys.agentHubTask,
                                      style: FilledButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        backgroundColor: p.acc,
                                        foregroundColor: p.accInk,
                                        textStyle: theme.textTheme.bodySmall,
                                      ),
                                      icon: const Icon(Icons.add_task_outlined, size: 16),
                                      label: Text(l10n.agentHubTask),
                                      onPressed: () => _hubTaskFrom(m),
                                    )),
                                  ],
                                )
                              : _tagged(m, SelectableText(
                                  m.text,
                                  style: TextStyle(
                                    color: m.isError ? p.red : p.ink,
                                  ),
                                )),
                        ),
                      );
                    },
                  ),
          ),
          if (_pending case final p?)
            withContainerSemanticsId(AgentChatIds.agentConfirmCard, Card(
              key: AgentChatKeys.agentConfirmCard,
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.read ? l10n.agentReadTitle : l10n.agentConfirmTitle,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      p.read
                          ? l10n.agentReadRoom(plainName(p.room))
                          : l10n.agentConfirmRoom(plainName(p.room)),
                    ),
                    ..._recipientLines(l10n, theme, p),
                    const SizedBox(height: 4),
                    withSemanticsId(AgentChatIds.agentConfirmText, Text(p.read ? l10n.agentReadNote : spelledText(p.text), key: AgentChatKeys.agentConfirmText)),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        withSemanticsId(AgentChatIds.agentConfirmDecline, TextButton(
                          key: AgentChatKeys.agentConfirmDecline,
                          onPressed: () => _decide(false),
                          child: Text(l10n.decline),
                        )),
                        withSemanticsId(AgentChatIds.agentConfirmSend, FilledButton(
                          key: AgentChatKeys.agentConfirmSend,
                          onPressed: () => _decide(true),
                          child: Text(p.read ? l10n.agentReadAllow : l10n.send),
                        )),
                      ],
                    ),
                  ],
                ),
              ),
            )),
          if (_client.model.isEmpty) AgentNoModelBar(onChoose: _pickModel),
          if (_busy) const AgentTypingPill(),
          if (_unavailable)
            withSemanticsId(
              AgentChatIds.agentStoreUnavailable,
              Padding(
                key: AgentChatKeys.agentStoreUnavailable,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Text(
                  l10n.agentStoreUnavailable,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ),
          if (_unavailable && _keyLost)
            withSemanticsId(
              AgentChatIds.agentStartOver,
              TextButton(
                key: AgentChatKeys.agentStartOver,
                onPressed: _busy ? null : _startOver,
                child: Text(l10n.agentStartOver),
              ),
            ),
          if (!_busy && !_usage.isEmpty)
            Padding(
              key: const ValueKey('agentUsage'),
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
              child: Text(
                l10n.agentUsageLine(
                  agentTokensLabel(_usage.inputTokens),
                  agentTokensLabel(_usage.cachedTokens),
                  agentTokensLabel(_usage.outputTokens),
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          // The same bar as the room chat, with the field and Send only: an
          // agent takes text, not files, voice, stickers or timers.
          BCInputBar(
            textOnly: true,
            controller: _controller,
            focusNode: _focusNode,
            onSend: _send,
            sendEnabled: !_busy && !_notRead,
            hintText: l10n.agentMessageHint,
            textFieldKey: AgentChatKeys.agentInput,
            fieldSemanticsId: AgentChatIds.agentInput,
            sendKey: AgentChatKeys.agentSend,
            sendSemanticsId: AgentChatIds.agentSend,
          ),
        ],
      ),
    );
  }
}
