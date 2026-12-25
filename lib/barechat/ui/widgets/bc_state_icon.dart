// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BC_STATE_ICON
// purpose: The leading icon of a menu row that switches something: on is the
//   accent colour on the soft accent ground, as the selected tab has it.
// invariant: the box is the same on and off, so rows do not move; the state is
//   also said to a screen reader unless the row already has a checkbox
//   ([BCStateIcon.announce] false).
// END_BC_STATE_ICON
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/material.dart';

class BCStateIcon extends StatelessWidget {
  final bool on;
  final bool announce;

  /// The row's icon; it takes size and colour from the theme around it.
  final Widget child;

  const BCStateIcon({
    super.key,
    required this.on,
    required this.child,
    this.announce = true,
  });

  @override
  Widget build(BuildContext context) {
    final p = BCPalette.of(context);
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: on ? p.accSoft : p.transparent,
        borderRadius: BorderRadius.circular(BCTokens.radiusChip),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: on
            ? IconTheme.merge(data: IconThemeData(color: p.acc), child: child)
            : child,
      ),
    );
    return announce ? Semantics(toggled: on, child: box) : box;
  }
}
