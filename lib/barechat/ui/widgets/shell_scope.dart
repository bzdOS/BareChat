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
// END_SHELL_SCOPE
import 'package:flutter/foundation.dart';

class ShellController {
  /// True while the three-column layout is on screen.
  bool paneActive = false;

  /// Room shown in the right pane; null shows the empty state.
  final ValueNotifier<String?> roomId;

  ShellController({String? initialRoomId})
    : roomId = ValueNotifier<String?>(initialRoomId);

  void openRoom(String id) => roomId.value = id;

  void dispose() => roomId.dispose();
}
