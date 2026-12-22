// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_list_row.dart
// purpose: The "Hub" line of the chat lists and of the sign-in screen; a tap
//   opens the hub page.
// intent: the hub is the app's own, so the line asks for no account, no agent
//   and no model key.
// END_AI_HEADER

import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_row.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show withSemanticsId;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

class HubListRow extends StatelessWidget {
  const HubListRow({super.key});

  @override
  Widget build(BuildContext context) => withSemanticsId(
    HubOverviewIds.entry,
    AgentChatRow(
      title: L10n.of(context).agentHubOverviewTitle,
      icon: Icons.hub_outlined,
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const HubOverviewPage())),
    ),
  );
}
