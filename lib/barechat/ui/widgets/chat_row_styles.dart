// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/ui/widgets/chat_row_styles.dart
// purpose: The letters of a chat list row: its name, its second line and its
//   time, for the row of a room and for every row drawn like one.
// intent: one place, so a row that is not a room cannot come out smaller.
// END_AI_HEADER

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';

/// The dense sizes of the design are for the desktop; a phone reads larger.
bool get _touch =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// purpose: the name of the row; an unread chat is heavier.
TextStyle chatRowTitleStyle({bool unread = false}) =>
    (_touch ? BCTokens.rowTitleTouch : BCTokens.itemTitle).copyWith(
      fontWeight: unread ? FontWeight.w700 : FontWeight.w600,
    );

/// purpose: the second line, muted.
TextStyle chatRowPreviewStyle(ThemeData theme) =>
    (_touch ? BCTokens.rowPreviewTouch : BCTokens.bodySmall).copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

/// purpose: the time at the end of the name's line.
TextStyle chatRowTimeStyle(ThemeData theme) =>
    (_touch ? BCTokens.rowTimeTouch : BCTokens.meta).copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

/// purpose: the corner of the avatar circle of a row: 38 px across on a
/// desktop (a row of 62), 48 px on a phone.
double get chatRowAvatarRadius => _touch ? 24 : 19;

/// purpose: the space above and below a row's content.
double chatRowVerticalPadding(bool compact) => compact ? 4 : (_touch ? 10 : 12);

/// purpose: the height of one row, for a jump to a row by its number.
double chatRowExtent(bool compact) =>
    2 * (chatRowAvatarRadius + chatRowVerticalPadding(compact));

/// purpose: a chosen or highlighted row: inset from the edges, rounded.
const EdgeInsets chatRowMargin = EdgeInsets.symmetric(horizontal: 8);
