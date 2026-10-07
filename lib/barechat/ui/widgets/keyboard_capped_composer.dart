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
/// Keyboard closed (`inset <= 0`): the child is returned unchanged — no
/// extra constraint and no behavior change.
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
    if (keyboardInset <= 0) return child;
    final cap = (screenHeight - keyboardInset) * 0.5;
    if (cap <= 0 || !cap.isFinite) return child;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: cap),
      child: child,
    );
  }
}
