// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// START_AI_HEADER
// purpose: The line above the agent's input while no model is chosen: says so and
//   opens the choice by one tap.
// input: onChoose - opens the model picker.
// output: AgentNoModelBar widget.
// END_AI_HEADER
import 'package:flutter/material.dart';

import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatIds, AgentChatKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/utils.dart';

class AgentNoModelBar extends StatelessWidget {
  final VoidCallback onChoose;

  const AgentNoModelBar({super.key, required this.onChoose});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Row(
        children: [
          Expanded(
            child: withSemanticsId(
              AgentChatIds.agentNoModel,
              Text(l10n.agentModelMissing, key: AgentChatKeys.agentNoModel),
            ),
          ),
          withSemanticsId(
            AgentChatIds.agentChooseModel,
            FilledButton(
              key: AgentChatKeys.agentChooseModel,
              onPressed: onChoose,
              child: Text(l10n.agentModelPickTitle),
            ),
          ),
        ],
      ),
    );
  }
}
