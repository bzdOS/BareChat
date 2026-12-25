// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SHELL_FRAME
// purpose: The app layout shell of design system 0.9.
// intent: Wide windows show three columns: the navigation rail, the chat list
//   and the open chat, where a tap on a room replaces the right pane in place.
//   Phones show one tab body full size with bottom tabs under it. The list
//   column reuses AdaptiveChatShell (split with its drag handle), so the chat
//   list itself is not rewritten.
// contract: Width below AdaptiveChatShell.wideBreakpoint shows the selected tab
//   body ([chats], [directory] or [settings]) above the tab bar; the tab bar is
//   hidden while the keyboard is up. At or above it, the chats tab shows rail +
//   [chats] + pane and the other tabs show rail + their body. A tab without a body
//   is not switched to in place: [onExternalTab] is called instead. The
//   background is BCPalette.of(context).bg.
// invariant: selecting a room in the wide layout never pushes a route.
// END_SHELL_FRAME
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_list.dart' show BCUserSearchDialog;
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AppShellIds, AppShellKeys;
import 'package:barechat/barechat/ui/utils.dart' show withContainerSemanticsId;
import 'package:barechat/barechat/ui/widgets/adaptive_chat_shell.dart';
import 'package:barechat/barechat/ui/widgets/shell_nav.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

class ShellFrame extends StatefulWidget {
  /// The chat list (narrow: the whole chats tab; wide: the list column).
  final Widget chats;

  /// The hub tab's body; null draws the app's own hub page.
  final Widget? hub;

  /// Bodies of the other tabs; null means the tab is reached by [onExternalTab].
  final Widget? directory;
  final Widget? settings;

  /// Called for a tab that has no body here (the host pushes its route).
  final ValueChanged<ShellTab>? onExternalTab;

  /// Show the tab bar on narrow windows.
  final bool narrowTabs;

  /// Pane content before any room is picked in the pane (e.g. the route's chat).
  final Widget? initialPane;

  /// Pane for a room picked in the list. Defaults to a BCChatView.
  final Widget Function(BuildContext context, String roomId)? paneBuilder;

  /// Shared with the list so a tap opens in the pane. Created when null.
  final ShellController? controller;

  /// Rail "new chat" button. Null uses the chat list's new-DM flow.
  final VoidCallback? onNewChat;

  /// The route a pane's chat takes when the window narrows and the phone
  /// layout (no pane) must show it as a page of its own. Defaults to the
  /// room's route; a shell that holds other chats (the agent's, without an
  /// account) names its own.
  final String Function(String roomId)? routeFor;

  const ShellFrame({
    super.key,
    required this.chats,
    this.hub,
    this.directory,
    this.settings,
    this.onExternalTab,
    this.narrowTabs = true,
    this.initialPane,
    this.paneBuilder,
    this.controller,
    this.onNewChat,
    this.routeFor,
  });

  @override
  State<ShellFrame> createState() => _ShellFrameState();
}

class _ShellFrameState extends State<ShellFrame> {
  ShellController? _own;
  ShellTab _tab = ShellTab.chats;

  ShellController get _ctl => widget.controller ?? (_own ??= ShellController());

  @override
  void dispose() {
    _ctl.paneActive = false;
    _own?.dispose();
    super.dispose();
  }

  Widget? _body(ShellTab t) => switch (t) {
    ShellTab.chats => widget.chats,
    ShellTab.hub => widget.hub ?? const HubOverviewPage(asTab: true),
    ShellTab.directory => widget.directory,
    ShellTab.settings => widget.settings,
  };

  void _select(ShellTab t) {
    if (t == _tab) return;
    if (_body(t) == null) {
      widget.onExternalTab?.call(t);
      return;
    }
    setState(() => _tab = t);
  }

  /// Same steps as the chat list's new-DM menu item: pick a user, create the
  /// DM, open it.
  Future<void> _newDm() async {
    final backend = BareChatBackend.screen();
    final userId = await showDialog<String>(
      context: context,
      builder: (ctx) => BCUserSearchDialog(
        search: backend.searchUserDirectory,
        resolveMxc: backend.resolveMxc,
      ),
    );
    if (userId == null || userId.isEmpty) return;
    final roomId = await backend.createRoom(
      isDm: true,
      inviteUserIds: [userId],
    );
    if (roomId == null || !mounted) return;
    if (_ctl.paneActive) {
      _ctl.openRoom(roomId);
    } else {
      context.go(roomLocation(roomId));
    }
  }

  /// The window became narrow while a room was open in the wide layout's pane:
  /// the phone layout has no pane, so the room opens as its own route and the
  /// chat stays on screen (the pane's room is cleared so a later widening starts
  /// from the route's chat, not a second copy).
  void _carryPaneRoomToRoute(ShellController ctl) {
    final id = ctl.roomId.value;
    if (id == null) return;
    // Both after the frame: roomId has listeners (list selection, rail), and
    // changing it inside build would mark them dirty mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ctl.roomId.value != id) return;
      ctl.roomId.value = null;
      context.go((widget.routeFor ?? roomLocation)(id));
    });
  }

  Widget _pane(BuildContext context, String? id) {
    final p = BCPalette.of(context);
    final Widget content;
    if (id == null) {
      content =
          widget.initialPane ??
          Center(
            child: Semantics(
              identifier: AppShellIds.chatPaneEmpty,
              child: Text(
                L10n.of(context).appShellSelectChat,
                key: AppShellKeys.chatPaneEmpty,
                style: TextStyle(color: p.ink3, fontSize: 14),
              ),
            ),
          );
    } else {
      content = KeyedSubtree(
        key: ValueKey<String>('shell-pane:$id'),
        child: ShellPaneScope(
          controller: _ctl,
          child: Builder(
            builder: (context) =>
                (widget.paneBuilder ?? _defaultPane)(context, id),
          ),
        ),
      );
    }
    // A plain container node: a merge here would fold the whole chat's
    // semantics into one node and lose every control's identifier.
    return Semantics(
      identifier: AppShellIds.chatPane,
      container: true,
      child: KeyedSubtree(
        key: AppShellKeys.chatPane,
        child: ColoredBox(color: p.bg, child: content),
      ),
    );
  }

  static Widget _defaultPane(BuildContext context, String roomId) =>
      BCChatView(roomId: roomId);

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final p = BCPalette.of(context);
    final wide = mq.size.width >= AdaptiveChatShell.wideBreakpoint;
    final ctl = _ctl;
    final Widget body;
    if (!wide) {
      ctl.paneActive = false;
      _carryPaneRoomToRoute(ctl);
      final tabs = widget.narrowTabs && mq.viewInsets.bottom == 0;
      body = Column(
        children: [
          Expanded(child: _body(_tab) ?? widget.chats),
          if (tabs) ShellTabBar(current: _tab, onSelect: _select),
        ],
      );
    } else {
      ctl.paneActive = _tab == ShellTab.chats;
      // The rail takes its 64 px out of the width everything inside sees, so
      // the nested shell's own width arithmetic stays right.
      final inner = mq.copyWith(
        size: Size(mq.size.width - ShellRail.width, mq.size.height),
      );
      final content = _tab == ShellTab.chats
          ? AdaptiveChatShell(
              forceSplit: true,
              sidebar: widget.chats,
              chat: ValueListenableBuilder<String?>(
                valueListenable: ctl.roomId,
                builder: (context, id, _) => _pane(context, id),
              ),
            )
          : (_body(_tab) ?? widget.chats);
      body = Row(
        children: [
          ShellRail(
            current: _tab,
            onSelect: _select,
            onNewChat: widget.onNewChat ?? _newDm,
          ),
          Expanded(
            child: MediaQuery(data: inner, child: content),
          ),
        ],
      );
    }
    return withContainerSemanticsId(
      AppShellIds.root,
      ColoredBox(key: AppShellKeys.root, color: p.bg, child: body),
    );
  }
}
