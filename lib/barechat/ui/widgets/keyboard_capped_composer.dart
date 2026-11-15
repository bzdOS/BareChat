// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter/material.dart';

/// Caps the chat composer's height while the software keyboard is open.
///
/// When the keyboard opens, the Scaffold shrinks the body by
/// `viewInsets.bottom`, but the composer keeps its own full-screen cap
/// (half of the whole screen). On a short screen that leaves the
/// timeline's `Expanded` with ~20 px: the conversation collapses the
/// moment the user taps the field. Capping the composer at half of the
/// keyboard-reduced body instead leaves the timeline at least half of
/// what is visible.
///
/// [keyboardInset] is `viewInsets.bottom` and [screenHeight] the full
/// screen height, both read from a `MediaQuery` ABOVE the Scaffold: the
/// Scaffold strips the inset it consumed from its body's `MediaQuery`,
/// so reading them here, inside the body, would always see zero.
/// Keyboard closed (`inset <= 0`): the constraint is unbounded, so the
/// child is laid out exactly as without the wrapper. The ConstrainedBox
/// stays in the tree in BOTH states on purpose: returning the bare child
/// when the keyboard is closed and wrapping it when open changes the
/// child's position in the element tree, so Flutter disposes the composer's
/// TextField and builds a new one the moment the keyboard starts to show.
/// The text input connection of the old field is closed, which hides the
/// keyboard it just opened (the field then reads as untypeable).
class KeyboardCappedComposer extends StatelessWidget {
  final double keyboardInset;
  final double screenHeight;
  final Widget child;

  const KeyboardCappedComposer({
    super.key,
    required this.keyboardInset,
    required this.screenHeight,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    var maxHeight = double.infinity;
    if (keyboardInset > 0) {
      final cap = (screenHeight - keyboardInset) * 0.5;
      if (cap > 0 && cap.isFinite) maxHeight = cap;
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: child,
    );
  }
}
