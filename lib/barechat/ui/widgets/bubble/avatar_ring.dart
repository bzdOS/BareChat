// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_AVATAR_RING

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).

/// REQ-THEME-019 (focus visibility, WCAG 2.1 SC 2.4.7): wraps a tappable
/// [child] whose own painted content is fully opaque and exactly fills the
/// tap target — the sender avatar (border ring + badges) being the
/// motivating case. Flutter's `Material` paints `InkWell`'s ink features
/// (splashes, hover tint, and the focus highlight) *underneath* its child,
/// never on top (`_RenderInkFeatures.paint` in the Flutter SDK's
/// material.dart draws ink features first, then calls `super.paint` for
/// the child) — so when the child is fully opaque with no exposed margin,
/// no `focusColor` choice can ever make the default highlight visible,
/// confirmed empirically (before this fix) by
/// test/barechat/focus_visibility_test.dart capturing zero differing
/// pixels within the avatar's own bounds between an unfocused and a
/// Tab-focused frame. This widget paints a real, explicit ring instead,
/// driven by `InkWell`'s own `onFocusChange` (not a second, competing
/// `Focus` node — Tab traversal still sees exactly the one focus stop
/// `InkWell` already creates). Small dedicated StatefulWidget, same
/// convention as `SpoilerReveal`/`HoverSelectRegion` elsewhere in this
/// otherwise-Stateless bubble.
class AvatarFocusRing extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final Color ringColor;
  final bool semanticsButton;
  final String semanticsLabel;
  const AvatarFocusRing({super.key, 
    required this.child,
    required this.onTap,
    required this.ringColor,
    required this.semanticsButton,
    required this.semanticsLabel,
  });

  @override
  State<AvatarFocusRing> createState() => _AvatarFocusRingState();
}

class _AvatarFocusRingState extends State<AvatarFocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: widget.semanticsButton,
      label: widget.semanticsLabel,
      child: Material(
        type: MaterialType.circle,
        color: BCTokens.light.transparent,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: widget.onTap,
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: Container(
            padding: _focused ? const EdgeInsets.all(BCTokens.space2) : EdgeInsets.zero,
            decoration: _focused
                ? ShapeDecoration(
                    shape: CircleBorder(
                      side: BorderSide(color: widget.ringColor, width: 2),
                    ),
                  )
                : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
