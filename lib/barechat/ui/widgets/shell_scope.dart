// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SHELL_SCOPE
// purpose: The link between the app shell's three-column layout and the chat
//   list that sits in its left column.
// intent: Design system 0.9 draws the wide layout as rail, list, open chat. A tap
//   on a room there must replace the right pane in place instead of pushing a
//   route. ShellFrame sets [paneActive] while it renders the pane; the list asks
//   [openRoom] first and only navigates by route when the pane is not showing.
// contract: openRoom(id) selects id in the pane and notifies [roomId] listeners;
//   it does nothing useful while [paneActive] is false, so callers check that first.
//   closeRoom() is its inverse (the pane shows its empty state again). closeChat(context)
//   is the ONE way a chat view leaves itself: it clears the pane when the chat is hosted
//   in one (ShellPaneScope above it), otherwise it navigates to /bc/rooms.
//   ListBesideScope.of(context) says whether the room list really stands beside
//   the chat; the shell that draws the split provides it, so a chat never
//   guesses that from the window width.
// END_SHELL_SCOPE
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

class ShellController {
  bool _paneActive = false;

  /// The controller whose three-column pane is on screen right now. A route
  /// pushed over the pane's page (room settings) sits outside its
  /// ShellPaneScope, so closeChat reaches the pane through this.
  static ShellController? _visiblePane;

  /// True while the three-column layout is on screen.
  bool get paneActive => _paneActive;
  set paneActive(bool v) {
    _paneActive = v;
    if (v) {
      _visiblePane = this;
    } else if (identical(_visiblePane, this)) {
      _visiblePane = null;
    }
  }

  /// Room shown in the right pane; null shows the empty state.
  final ValueNotifier<String?> roomId;

  ShellController({String? initialRoomId})
    : roomId = ValueNotifier<String?>(initialRoomId);

  void openRoom(String id) => roomId.value = id;

  /// Clears the pane's room so it shows its empty state again.
  void closeRoom() => roomId.value = null;

  void dispose() {
    if (identical(_visiblePane, this)) _visiblePane = null;
    roomId.dispose();
  }
}

/// Marks the subtree ShellFrame renders as the right pane's open chat, so the
/// chat can tell it sits in a pane (and not on its own route) when it closes.
class ShellPaneScope extends InheritedWidget {
  final ShellController controller;

  const ShellPaneScope({
    super.key,
    required this.controller,
    required super.child,
  });

  static ShellController? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellPaneScope>()?.controller;

  @override
  bool updateShouldNotify(ShellPaneScope old) => controller != old.controller;
}

/// Marks the chat that AdaptiveChatShell draws with the room list beside it.
/// Without it there is nothing on screen to go back to but the back button.
class ListBesideScope extends InheritedWidget {
  const ListBesideScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ListBesideScope>() != null;

  @override
  bool updateShouldNotify(ListBesideScope old) => false;
}

/// The one way an open chat leaves the screen (back arrow, Esc, edge swipe,
/// leave, forget, room gone). In a ShellFrame pane the route stays `/bc/rooms`,
/// so `go` alone would do nothing: the pane's room is cleared instead. Anywhere
/// else the chat is its own route and the app goes to the room list.
void closeChat(BuildContext context) {
  final pane = ShellPaneScope.maybeOf(context);
  if (pane != null) {
    pane.closeRoom();
    return;
  }
  // On a route (settings pushed from the pane's chat, or the chat's own
  // route): a pane showing under it still holds the room, and `go` back to the
  // list reuses that page, so clear the pane's room too.
  ShellController._visiblePane?.closeRoom();
  context.go('/bc/rooms');
}
