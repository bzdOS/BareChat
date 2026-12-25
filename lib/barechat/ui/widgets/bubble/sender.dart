// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_SENDER

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';

/// Small palette of distinguishable sender colors.
/// Design-system 0.9 accent hues, so light, dark and OLED each get the
/// variant tuned for their background.
List<Color> _senderPalette(BCPalette p) => <Color>[
  p.red,
  p.violet,
  p.blue,
  p.acc,
  p.amber,
  p.slate,
  p.amberHi,
  p.acc2,
];

/// Deterministic color for a sender: same id maps to the same palette
/// entry for the whole app session.
Color senderColor(String? senderId, BCPalette palette) {
  final id = senderId ?? '';
  final colors = _senderPalette(palette);
  return colors[id.hashCode.abs() % colors.length];
}

/// Bridge name for a bridged message sender, or null for normal users.
/// See [bridgeNameFromUserId] (ui/utils.dart) for the id convention this
/// detects — shared with story_visibility_settings.dart's bridge warning.
String? bridgeNameOf(BCEvent event) =>
    bridgeNameFromUserId(event.senderId);

extension BubbleSender on BCMessageBubbleInputs {
  /// Shared Tooltip message / Semantics label for the header avatar's
  /// tappable region: the sender's name/id, plus a "tap to view profile"
  /// hint only when [onViewProfile] is actually wired up (so the hint is
  /// never misleading), plus a "new message" suffix when [isNew]. Factored
  /// out so the Tooltip (mouse hover) and Semantics (screen reader/keyboard)
  /// labels for REQ-THEME-019's InkWell fix stay identical by construction.
  String avatarSemanticsLabel(
    VoidCallback? onViewProfile,
    bool isNew,
    L10n? l10n,
  ) {
    final name = event.senderName ?? event.senderId ?? '';
    final base = onViewProfile != null
        ? (l10n?.chatViewAvatarTapToViewProfile(name) ??
              '$name — tap to view profile')
        : name;
    if (!isNew) return base;
    return l10n?.chatViewAvatarNewMessageLabel(base) ?? '$base — new message';
  }

  // presenceColor/presenceLabel (REQ-CHAT-060) moved to ui/utils.dart as
  // top-level functions so REQ-MISC-003's chat-list presence dot
  // (chat_list_item.dart) can share the exact same color/label mapping
  // instead of duplicating it — this class's own uses below now call
  // those directly.

  /// Muted color for the small "Forwarded" tag above the body.
  Color forwardedTagColor(ThemeData theme) => outgoing
      ? theme.colorScheme.onPrimary
      : theme.colorScheme.onSurfaceVariant;
}
