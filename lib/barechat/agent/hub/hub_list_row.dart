// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_list_row.dart
// purpose: The "Hub" line of the chat lists and the "Hub" button of the sign-in
//   screen; a tap opens the hub page.
// intent: the hub is the app's own, so the line asks for no account, no agent
//   and no model key.
// END_AI_HEADER

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_row.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show withSemanticsId;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

void _openHub(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute(builder: (_) => const HubOverviewPage()));

/// The chat list's line: how many tasks are open once the hub was read, else
/// what is in it. Drawing it does not open the hub.
class HubListRow extends StatelessWidget {
  const HubListRow({super.key});

  @override
  Widget build(BuildContext context) => withSemanticsId(
    HubOverviewIds.entry,
    ValueListenableBuilder<int?>(
      valueListenable: HubCore.instance.openTasks,
      builder: (context, open, _) => AgentChatRow(
        title: L10n.of(context).agentHubOverviewTitle,
        preview: open == null || open == 0
            ? L10n.of(context).hubRowHint
            : L10n.of(context).hubOpenCount(open),
        icon: Icons.hub_outlined,
        onTap: () => _openHub(context),
      ),
    ),
  );
}

/// The sign-in screen's button, the pair of "continue without an account".
class HubEntryButton extends StatelessWidget {
  const HubEntryButton({super.key, required this.style});

  final ButtonStyle style;

  @override
  Widget build(BuildContext context) => withSemanticsId(
    HubOverviewIds.entry,
    OutlinedButton.icon(
      style: style,
      onPressed: () => _openHub(context),
      icon: const Icon(Icons.hub_outlined, size: 18),
      label: Text(L10n.of(context).agentHubOverviewTitle),
    ),
  );
}
