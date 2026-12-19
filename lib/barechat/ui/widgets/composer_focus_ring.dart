// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/design_tokens.g.dart' show BCPalette;
import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:flutter/material.dart';

/// Focus indication for the chat composer. BCInputBar draws its own top
/// separator, so the indicator must not frame the row: a four-sided outline
/// put two stray vertical lines at the edges of the content column and a
/// second horizontal line over the composer's top. Focused, this draws one
/// 1dp line under the row only; unfocused the same edge is transparent so the
/// layout never shifts.
class ComposerFocusRing extends StatelessWidget {
  final FocusNode focusNode;
  final Widget child;

  const ComposerFocusRing({
    super.key,
    required this.focusNode,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: focusNode,
      builder: (context, _) {
        return AnimatedContainer(
          duration: reduceMotionOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 150),
          margin: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: focusNode.hasFocus
                    ? Theme.of(context).colorScheme.outline
                    : BCPalette.of(context).transparent,
                width: 1,
              ),
            ),
          ),
          child: child,
        );
      },
    );
  }
}
