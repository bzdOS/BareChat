// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentListEntryIds, AgentListEntryKeys;
import 'package:barechat/barechat/ui/utils.dart' show withSemanticsId;

enum _RowAction { rename, delete }

/// Chat-list rows of the agent. Always visible: with a key there is one row per
/// conversation (a long press renames or deletes one) and a row that starts a
/// new one; before the first message a single row opens a new chat. Without a
/// key the row invites the user to add one and opens the key page. Rebuilds
/// when the key or the conversations change.
class AgentListEntry extends StatefulWidget {
  final AgentStore? store;
  const AgentListEntry({super.key, this.store});

  @override
  State<AgentListEntry> createState() => _AgentListEntryState();
}

class _AgentListEntryState extends State<AgentListEntry> {
  late final AgentStore _store = widget.store ?? AgentStore.instance;
  bool _has = false;
  // False until the store has answered once: before that the row is empty, never the
  // "add an API key" row (a tap on it, in the gap after a cold start, opened the key page).
  bool _loaded = false;
  List<AgentConversation> _chats = const [];

  @override
  void initState() {
    super.initState();
    _store.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    _store.removeListener(_refresh);
    super.dispose();
  }

  static bool _same(List<AgentConversation> a, List<AgentConversation> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id ||
          a[i].title != b[i].title ||
          a[i].preview != b[i].preview) {
        return false;
      }
    }
    return true;
  }

  Future<void> _refresh() async {
    var has = _has;
    try {
      final sel = await _store.loadSelection();
      has = await _store.hasKey(sel.provider ?? AgentProvider.anthropic);
    } catch (e) {
      // No key known: the add-a-key row, which ends the loading state too.
      AgentLog.error('AgentListEntry', 'key_not_read', cause: e);
    }
    // The key answers first so the row leaves its empty loading state at once;
    // the conversations (a file read) follow.
    if (mounted && (!_loaded || has != _has)) {
      setState(() {
        _loaded = true;
        _has = has;
      });
    }
    var chats = _chats;
    try {
      chats = await _store.loadConversations();
    } catch (e) {
      // The rows stay as they were; the next change reads again.
      AgentLog.error('AgentListEntry', 'conversations_not_loaded', cause: e);
    }
    if (mounted && !_same(chats, _chats)) {
      setState(() => _chats = chats);
    }
  }

  /// A row among the rooms says whose it is first: the device scenarios and
  /// the user find the agent's rows by that name, then the conversation.
  static String rowTitle(String agentName, String title) =>
      title.isEmpty ? agentName : '$agentName: $title';

  void _open(String? conversationId) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            AgentChatView(store: _store, conversationId: conversationId),
      ),
    );
  }

  /// A long press: what can be done with this conversation.
  Future<void> _menu(AgentConversation c) async {
    final l10n = L10n.of(context);
    final action = await showModalBottomSheet<_RowAction>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: AgentListEntryKeys.agentListRename,
              leading: const Icon(Icons.edit_outlined),
              title: Text(l10n.agentRenameChat),
              onTap: () => Navigator.of(ctx).pop(_RowAction.rename),
            ),
            ListTile(
              key: AgentListEntryKeys.agentListDelete,
              leading: const Icon(Icons.delete_outline),
              title: Text(l10n.delete),
              onTap: () => Navigator.of(ctx).pop(_RowAction.delete),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _RowAction.rename:
        await _rename(c);
      case _RowAction.delete:
        await _confirmDelete(c);
      case null:
        break;
    }
  }

  Future<void> _rename(AgentConversation c) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _RenameDialog(initial: c.title),
    );
    if (name != null) await _store.renameConversation(c.id, name);
  }

  Future<void> _confirmDelete(AgentConversation c) async {
    final l10n = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.agentDeleteChatTitle),
        content: Text(l10n.agentDeleteChatBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            key: AgentListEntryKeys.agentListDeleteConfirm,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (ok == true) await _store.deleteConversation(c.id);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    if (!_loaded) return const SizedBox.shrink();
    if (!_has) {
      return ListTile(
        key: AgentListEntryKeys.agentListEntrySetup,
        leading: const CircleAvatar(child: Icon(Icons.smart_toy_outlined)),
        title: Text(l10n.agentName),
        subtitle: Text(l10n.agentListEntryPrompt),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => AgentSettingsPage(store: _store)),
        ),
      );
    }
    if (_chats.isEmpty) {
      return withSemanticsId(
        AgentListEntryIds.agentListEntry,
        ListTile(
          key: AgentListEntryKeys.agentListEntry,
          leading: const CircleAvatar(child: Icon(Icons.smart_toy_outlined)),
          title: Text(l10n.agentName),
          onTap: () => _open(null),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final c in _chats)
          withSemanticsId(
            AgentListEntryIds.agentListChat,
            ListTile(
              key: AgentListEntryKeys.agentListChat(c.id),
              leading: const CircleAvatar(
                child: Icon(Icons.smart_toy_outlined),
              ),
              title: Text(
                rowTitle(l10n.agentName, c.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: c.preview.isEmpty
                  ? null
                  : Text(
                      c.preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              onTap: () => _open(c.id),
              onLongPress: () => _menu(c),
            ),
          ),
        ListTile(
          key: AgentListEntryKeys.agentListNewChat,
          leading: const CircleAvatar(child: Icon(Icons.add_comment_outlined)),
          title: Text(l10n.agentNewChat),
          onTap: () => _open(null),
        ),
      ],
    );
  }
}

/// The name of a conversation. Owns its controller: the dialog is still drawn
/// while it closes, so the controller cannot be disposed by whoever opened it.
class _RenameDialog extends StatefulWidget {
  final String initial;
  const _RenameDialog({required this.initial});

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AlertDialog(
      title: Text(l10n.agentRenameChatTitle),
      content: TextField(
        key: AgentListEntryKeys.agentListRenameField,
        controller: _controller,
        autofocus: true,
        maxLength: AgentConversation.titleMax,
        decoration: InputDecoration(hintText: l10n.agentRenameChatHint),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        TextButton(
          key: AgentListEntryKeys.agentListRenameConfirm,
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
