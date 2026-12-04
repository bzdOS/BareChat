// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:barechat/barechat/agent/mcp/mcp_page.dart';
import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatIds, AgentChatKeys;
import 'package:barechat/barechat/ui/utils.dart';

/// Small dedicated chat view for the on-device agent contact. It is not a
/// Matrix room. Only the send_message_to_contact tool posts to a room, and
/// only after the user confirmed it in this chat.
class AgentChatView extends StatefulWidget {
  final AgentClient? client;
  final AgentStore? store;

  /// Tools the agent may call. Defaults to reminders and sending into the
  /// user's rooms through the real backend.
  final ToolRegistry? tools;
  const AgentChatView({super.key, this.client, this.store, this.tools});

  @override
  State<AgentChatView> createState() => _AgentChatViewState();
}

class _AgentChatViewState extends State<AgentChatView> {
  late final AgentStore _store = widget.store ?? AgentStore.instance;
  late final AgentClient _client =
      widget.client ?? AgentClient(http.Client());
  final _controller = TextEditingController();
  List<AgentMessage> _messages = [];
  bool _busy = false;
  ToolConfirmation? _pending;
  Completer<bool>? _decision;
  late final ToolRegistry _tools = widget.tools ?? _defaultTools();

  static ToolRegistry _defaultTools() => ToolRegistry([
    CreateReminderTool(ReminderStore()),
    ListRoomsTool(() {
      try {
        return [
          for (final r in BareChatBackend().rooms)
            if (r.membership == BCMembership.join)
              RoomEntry(r.id, r.displayName, isDirect: r.isDirectChat),
        ];
      } catch (_) {
        return const [];
      }
    }),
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
        await BareChatBackend().sendTextMessage(id, text);
      },
    ),
  ]);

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
    _store.loadHistory().then((h) {
      if (mounted) setState(() => _messages = h);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _errorText(L10n l10n, AgentException e) => switch (e.kind) {
    AgentErrorKind.badKey => l10n.agentErrorBadKey,
    AgentErrorKind.network => l10n.agentErrorNetwork,
    AgentErrorKind.http => l10n.agentErrorHttp(e.status ?? 0),
    AgentErrorKind.emptyReply => l10n.agentErrorEmpty,
    AgentErrorKind.toolLoopCap => l10n.agentErrorToolLoop,
  };

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _busy) return;
    final l10n = L10n.of(context);
    _controller.clear();
    setState(() {
      _messages = [..._messages, AgentMessage('user', text)];
      _busy = true;
    });
    final key = await _store.readKey();
    AgentMessage reply;
    if (key == null) {
      reply = AgentMessage('assistant', l10n.agentNoKey, isError: true);
    } else {
      try {
        reply = AgentMessage(
          'assistant',
          await _client.run(
            key,
            _messages,
            tools: _tools,
            confirm: _confirm,
            onToolResult: (name, result) {
              if (mounted) {
                setState(() {
                  _messages = [
                    ..._messages,
                    AgentMessage('tool', result, toolName: name),
                  ];
                });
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
    if (!mounted) return;
    setState(() {
      _messages = [..._messages, reply];
      _busy = false;
    });
    await _store.saveHistory(_messages);
  }

  Future<void> _clear() async {
    setState(() => _messages = []);
    await _store.saveHistory(const []);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.agentName),
        actions: [
          if (PlatformInfos.isDesktop)
            withSemanticsId(AgentChatIds.agentMcp, IconButton(
              key: AgentChatKeys.agentMcp,
              tooltip: l10n.agentMcpTitle,
              icon: const Icon(Icons.extension_outlined),
              onPressed: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const McpPage())),
            )),
          withSemanticsId(AgentChatIds.agentClear, IconButton(
            key: AgentChatKeys.agentClear,
            tooltip: l10n.agentClearChat,
            icon: const Icon(Icons.delete_outline),
            onPressed: _messages.isEmpty ? null : _clear,
          )),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _messages.isEmpty
                ? Center(child: Text(l10n.agentEmptyChat))
                : ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.all(12),
                    itemCount: _messages.length,
                    itemBuilder: (_, i) {
                      final m = _messages[_messages.length - 1 - i];
                      final mine = m.role == 'user';
                      final scheme = theme.colorScheme;
                      if (m.role == 'tool') {
                        return Padding(
                          key: AgentChatKeys.agentToolRow,
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              Icon(
                                Icons.build_outlined,
                                size: 14,
                                color: scheme.outline,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${m.toolName}: ${m.text}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      return Align(
                        alignment: mine
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 3),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          constraints: const BoxConstraints(maxWidth: 520),
                          decoration: BoxDecoration(
                            color: m.isError
                                ? scheme.errorContainer
                                : mine
                                ? scheme.primaryContainer
                                : scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: SelectableText(m.text),
                        ),
                      );
                    },
                  ),
          ),
          if (_pending case final p?)
            withSemanticsId(AgentChatIds.agentConfirmCard, Card(
              key: AgentChatKeys.agentConfirmCard,
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.agentConfirmTitle,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    Text(l10n.agentConfirmRoom(p.room)),
                    const SizedBox(height: 4),
                    withSemanticsId(AgentChatIds.agentConfirmText, Text(p.text, key: AgentChatKeys.agentConfirmText)),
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
                          child: Text(l10n.send),
                        )),
                      ],
                    ),
                  ],
                ),
              ),
            )),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
              child: Row(
                children: [
                  Expanded(
                    child: withSemanticsId(AgentChatIds.agentInput, TextField(
                      key: AgentChatKeys.agentInput,
                      controller: _controller,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        hintText: l10n.agentMessageHint,
                      ),
                    )),
                  ),
                  withSemanticsId(AgentChatIds.agentSend, IconButton(
                    key: AgentChatKeys.agentSend,
                    tooltip: l10n.send,
                    icon: const Icon(Icons.send),
                    onPressed: _busy ? null : _send,
                  )),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
