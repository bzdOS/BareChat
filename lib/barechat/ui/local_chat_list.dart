// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:barechat/config/themes.dart';
import 'package:barechat/barechat/agent/hub/hub_list_row.dart';
import 'package:barechat/barechat/agent/domain/agent_log.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/reminders_runtime.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_row.dart';
import 'package:barechat/barechat/agent/ui/agent_list_entry.dart';
import 'package:barechat/barechat/ui/add_account.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show LocalHomeIds, LocalHomeKeys;
import 'package:barechat/barechat/ui/local_location.dart' show localChatRoute;
import 'package:barechat/barechat/ui/utils.dart'
    show withSemanticsId, withSemanticsIdAndTooltip;
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// The chats tab of the shell when there is no Matrix account: the same list
/// screen as the signed-in one (header, search, rows drawn as the rows of
/// rooms) holding the conversations with the agent, and, as a row of its own,
/// the way to add an account. Opening a conversation does what a room does: in
/// the wide layout it fills the pane beside the list, on a phone it is a page
/// of its own.
class BCLocalChatList extends StatefulWidget {
  /// The shell this list sits in (its pane); null when the list stands alone.
  final ShellController? shell;
  final AgentStore? store;
  const BCLocalChatList({super.key, this.shell, this.store});

  @override
  State<BCLocalChatList> createState() => _BCLocalChatListState();
}

class _BCLocalChatListState extends State<BCLocalChatList> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    AgentLog.event('BCLocalChatList', 'opened');
    // The signed-in chat list puts the reminders back on the clock once it is
    // up; with no account it never is. The notifications plugin is already
    // initialised by then (the backend does it at start-up). Safe to run twice.
    unawaited(AgentReminders.instance.restore());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Opens a conversation (null: a new one, which has an id from the start and
  /// is in the list from its first message on).
  void _open(String? conversationId) {
    final id = conversationId ?? AgentStore.newId();
    final pane = widget.shell;
    if (pane != null && pane.paneActive) {
      pane.openRoom(id);
      return;
    }
    context.push(localChatRoute(id));
  }

  void _addAccount() => context.push(addAccountRoute);

  void _clearSearch() {
    _search.clear();
    setState(() => _query = '');
  }

  Widget _searchField(L10n l10n) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
    child: Semantics(
      identifier: LocalHomeIds.localSearch,
      label: l10n.chatListSearchChatsSemantics,
      child: TextField(
        key: LocalHomeKeys.localSearch,
        controller: _search,
        onChanged: (v) => setState(() => _query = v),
        decoration: InputDecoration(
          labelText: l10n.chatListSearchChatsSemantics,
          prefixIcon: const BCIcon(BCIcons.search, size: 20),
          isDense: true,
          enabledBorder: FluffyThemes.quietFieldBorder(context),
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  tooltip: l10n.clearSearch,
                  icon: const BCIcon(BCIcons.x, size: 18),
                  onPressed: _clearSearch,
                ),
        ),
      ),
    ),
  );

  Widget _list(L10n l10n, String? openId) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 1200),
      child: ListView(
        children: [
          _searchField(l10n),
          AgentListEntry(
            store: widget.store,
            onOpen: _open,
            query: _query,
            selectedId: openId,
          ),
          if (_query.isEmpty) const HubListRow(),
          // Not among the conversations while one is being looked for.
          if (_query.isEmpty) ...[
            const Divider(height: 24),
            withSemanticsId(
              LocalHomeIds.localAddAccount,
              AgentChatRow(
                key: LocalHomeKeys.localAddAccount,
                title: l10n.addAccount,
                preview: l10n.localHomeAddAccountHint,
                glyph: BCIcons.userPlus,
                onTap: _addAccount,
              ),
            ),
          ],
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final pane = widget.shell;
    return Scaffold(
      appBar: AppBar(
        // A tab of the shell, not a page to go back from (also when the route
        // under it is the page of a chat).
        automaticallyImplyLeading: false,
        title: Semantics(header: true, child: Text(l10n.chats)),
        actions: [
          withSemanticsIdAndTooltip(
            LocalHomeIds.localAddAccountAction,
            l10n.addAccount,
            IconButton(
              key: LocalHomeKeys.localAddAccountAction,
              tooltip: l10n.addAccount,
              icon: const BCIcon(BCIcons.userPlus),
              onPressed: _addAccount,
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: pane == null
            ? _list(l10n, null)
            // The row of the chat open in the pane carries the selected tint.
            : ValueListenableBuilder<String?>(
                valueListenable: pane.roomId,
                builder: (context, id, _) =>
                    _list(l10n, pane.paneActive ? id : null),
              ),
      ),
    );
  }
}
