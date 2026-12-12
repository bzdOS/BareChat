// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LOCAL_HOME
// purpose: The app without a Matrix account: the same shell as the signed-in
//   one (chats, discover and settings; the rail and the open chat beside the
//   list when wide), holding the conversations with the agent.
// intent: The agent talks to the AI provider with the user's own key and needs
//   no account, so a user who has none gets the app, not a stub: the chat list,
//   the way a chat opens and closes, the tabs are those of the signed-in app,
//   and "Add account" is one more action in it. After signing in the chat list
//   at /bc/rooms shows the same conversations among the rooms.
// contract: `/bc/local` is the shell; `/bc/local/:conv` is one conversation
//   open. In the wide layout a tap on a row opens the chat in the pane and the
//   route stays; on a phone it pushes `/bc/local/:conv`, whose page is the chat
//   alone. Back from a chat that is a page pops it, or goes to `/bc/local` when
//   there is nothing to pop (a window opened on the chat's own address).
// END_LOCAL_HOME
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/ui/local_chat_list.dart';
import 'package:barechat/barechat/ui/local_location.dart';
import 'package:barechat/barechat/ui/local_tabs.dart';
import 'package:barechat/barechat/ui/widgets/adaptive_chat_shell.dart'
    show AdaptiveChatShell;
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class BCLocalHome extends StatefulWidget {
  /// The conversation the route names; null for the shell itself.
  final String? conversationId;

  /// Test seam: the agent's store (the app's own when null).
  final AgentStore? store;
  const BCLocalHome({super.key, this.conversationId, this.store});

  @override
  State<BCLocalHome> createState() => _BCLocalHomeState();
}

class _BCLocalHomeState extends State<BCLocalHome> {
  final ShellController _shell = ShellController();

  @override
  void dispose() {
    _shell.dispose();
    super.dispose();
  }

  /// Back from a chat that is a page of its own.
  void _closePage() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(localHomeRoute);
    }
  }

  /// A new conversation in place of the one on this page.
  void _newOnPage() =>
      context.pushReplacement(localChatRoute(AgentStore.newId()));

  void _newInPane() => _shell.openRoom(AgentStore.newId());

  /// The rail's button: a new conversation where chats open.
  void _newChat() {
    if (_shell.paneActive) {
      _newInPane();
    } else {
      context.push(localChatRoute(AgentStore.newId()));
    }
  }

  Widget _chat(String id, {required bool inPane}) => AgentChatView(
    key: ValueKey<String>('local-chat:$id'),
    store: widget.store,
    conversationId: id,
    onClose: inPane ? _shell.closeRoom : _closePage,
    onNewChat: inPane ? _newInPane : _newOnPage,
  );

  @override
  Widget build(BuildContext context) {
    final open = widget.conversationId;
    final wide =
        MediaQuery.sizeOf(context).width >= AdaptiveChatShell.wideBreakpoint;
    // The phone layout has no pane: the conversation is the whole page.
    if (open != null && !wide) return _chat(open, inPane: false);
    return ShellFrame(
      controller: _shell,
      chats: BCLocalChatList(shell: _shell, store: widget.store),
      directory: const BCLocalDirectory(),
      settings: BCLocalSettings(store: widget.store),
      initialPane: open == null ? null : _chat(open, inPane: false),
      paneBuilder: (context, id) => _chat(id, inPane: true),
      onNewChat: _newChat,
      routeFor: localChatRoute,
    );
  }
}
