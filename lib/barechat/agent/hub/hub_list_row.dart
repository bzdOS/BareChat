// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/agent/hub/hub_list_row.dart
// purpose: The "Hub" line of the chat lists and the "Hub" button of the sign-in
//   screen; a tap opens the hub page. The line of a connected hub also says how
//   its link is: no connection, updated (when) or exchanging; a failure that
//   stands is said under its name by the phrase the hub page shows.
// intent: the hub is the app's own, so the line asks for no account, no agent
//   and no model key.
// intent: the link is what [HubCore] last read for the hub page; before the page
//   the line asks only what the last exchange left on disk ([HubCore.peek]).
// END_AI_HEADER

import 'dart:async';

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/hub/hub_failure.dart';
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_row.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart'
    show formatTimestamp, withContainerSemanticsId, withSemanticsId;
import 'package:barechat/barechat/ui/widgets/chat_row_styles.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

void _openHub(BuildContext context) => Navigator.of(
  context,
).push(MaterialPageRoute(builder: (_) => const HubOverviewPage()));

/// The chat list's line: how many tasks are open once the hub was read, else
/// what is in it, and the state of a connected hub's link. Drawing it does not
/// open the hub.
class HubListRow extends StatefulWidget {
  const HubListRow({super.key});

  @override
  State<HubListRow> createState() => _HubListRowState();
}

class _HubListRowState extends State<HubListRow> {
  @override
  void initState() {
    super.initState();
    unawaited(HubCore.instance.peek());
  }

  // START_HUB_LIST_ROW_LINK
  /// purpose: the line's one word on the link.
  /// input: the state the core last answered; whether a sync runs now.
  /// output: key revoked, refused, no connection, updated (when) or exchanging;
  ///   null for a hub not read yet or of this device alone, which has no link to
  ///   speak of.
  static String? _linkText(
    BuildContext context,
    HubSyncState? link,
    bool exchanging,
  ) {
    if (link == null || !(link.joined || link.joining)) return null;
    final l10n = L10n.of(context);
    // Changes turned down or a key not taken: the link does not carry them.
    if (hubFailureWord(l10n, link) case final word?) return word;
    if (exchanging ||
        link.state == 'syncing' ||
        (link.joining && !link.waiting)) {
      return l10n.chatListSyncingTooltip;
    }
    final at = link.at;
    if (link.state != 'synced' || at == null) return l10n.hubOffline;
    return l10n.hubUpdatedAt(
      formatTimestamp(at * 1000, Localizations.localeOf(context)),
    );
  }
  // END_HUB_LIST_ROW_LINK

  @override
  Widget build(BuildContext context) {
    final core = HubCore.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([
        core.openTasks,
        core.link,
        core.exchanging,
      ]),
      builder: (context, _) {
        final l10n = L10n.of(context);
        final open = core.openTasks.value;
        final state = core.link.value;
        final failure = state?.failure;
        final link = _linkText(context, core.link.value, core.exchanging.value);
        final row = AgentChatRow(
          title: l10n.agentHubOverviewTitle,
          preview: failure != null
              ? hubFailureText(l10n, failure, state?.reason)
              : open == null || open == 0
              ? l10n.hubRowHint
              : l10n.hubOpenCount(open),
          glyph: BCIcons.hubd,
          trailing: link == null
              ? null
              : Semantics(
                  identifier: HubOverviewIds.rowState,
                  container: true,
                  child: Text(link, style: chatRowTimeStyle(Theme.of(context))),
                ),
          onTap: () => _openHub(context),
        );
        // With the state inside, the line keeps a node of its own for it.
        return link == null
            ? withSemanticsId(HubOverviewIds.entry, row)
            : withContainerSemanticsId(HubOverviewIds.entry, row);
      },
    );
  }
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
      icon: const BCIcon(BCIcons.hubd, size: 18),
      label: Text(L10n.of(context).agentHubOverviewTitle),
    ),
  );
}
