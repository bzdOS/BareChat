// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentListEntryKeys;

/// Chat-list row for the agent contact. Always visible: with a key it opens
/// the agent chat, without one it invites the user to add a key and opens the
/// key page. Rebuilds when the key is added or removed.
class AgentListEntry extends StatefulWidget {
  final AgentStore? store;
  const AgentListEntry({super.key, this.store});

  @override
  State<AgentListEntry> createState() => _AgentListEntryState();
}

class _AgentListEntryState extends State<AgentListEntry> {
  late final AgentStore _store = widget.store ?? AgentStore.instance;
  bool _has = false;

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

  Future<void> _refresh() async {
    final sel = await _store.loadSelection();
    final has = await _store.hasKey(sel.provider ?? AgentProvider.anthropic);
    if (mounted && has != _has) setState(() => _has = has);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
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
    return ListTile(
      key: AgentListEntryKeys.agentListEntry,
      leading: const CircleAvatar(child: Icon(Icons.smart_toy_outlined)),
      title: Text(l10n.agentName),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => AgentChatView(store: _store)),
      ),
    );
  }
}
