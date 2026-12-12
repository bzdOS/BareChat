// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/reminders_runtime.dart';
import 'package:barechat/barechat/agent/ui/agent_list_entry.dart';
import 'package:barechat/barechat/agent/ui/agent_settings_page.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentHomeIds, AgentHomeKeys;
import 'package:barechat/barechat/ui/utils.dart'
    show withSemanticsId, withSemanticsIdAndTooltip;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

/// The agent on a screen of its own, for a user who is not signed in to
/// Matrix: the chat list, where the agent's rows live, needs an account, and
/// the agent does not (it talks to the AI provider with the user's own key).
/// The rows are the same ones, so a conversation started here is in the chat
/// list after signing in. A note says what the agent cannot do without an
/// account.
class AgentHomePage extends StatefulWidget {
  final AgentStore? store;
  const AgentHomePage({super.key, this.store});

  @override
  State<AgentHomePage> createState() => _AgentHomePageState();
}

class _AgentHomePageState extends State<AgentHomePage> {
  @override
  void initState() {
    super.initState();
    final signedIn = BareChatBackend().isLoggedIn;
    AgentLog.event('AgentHomePage', 'opened', {'matrix_signed_in': signedIn});
    // The chat list puts the reminders back on the clock once it is up; with
    // no account it never is. The notifications plugin is already initialised
    // by then (the backend does it at start-up). Safe to run twice.
    unawaited(AgentReminders.instance.restore());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final signedIn = BareChatBackend().isLoggedIn;
    return Scaffold(
      appBar: AppBar(
        title: Semantics(header: true, child: Text(l10n.agentName)),
        actions: [
          withSemanticsIdAndTooltip(
            AgentHomeIds.agentHomeSettings,
            l10n.agentSettingsTitle,
            IconButton(
              key: AgentHomeKeys.agentHomeSettings,
              tooltip: l10n.agentSettingsTitle,
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => AgentSettingsPage(store: widget.store),
                ),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          children: [
            if (!signedIn)
              withSemanticsId(
                AgentHomeIds.agentHomeNote,
                Padding(
                  key: AgentHomeKeys.agentHomeNote,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Text(
                    l10n.agentHomeSignedOutNote,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            AgentListEntry(store: widget.store),
          ],
        ),
      ),
    );
  }
}
