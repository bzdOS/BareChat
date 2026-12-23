// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: lib/barechat/ui/widgets/chat_row_styles.dart
// purpose: The letters of a chat list row: its name, its second line and its
//   time, for the row of a room and for every row drawn like one.
// intent: one place, so a row that is not a room cannot come out smaller.
// END_AI_HEADER

import 'package:flutter/material.dart';

/// purpose: the name of the row; an unread chat is heavier.
TextStyle chatRowTitleStyle({bool unread = false}) => TextStyle(
  fontWeight: unread ? FontWeight.w600 : FontWeight.normal,
  fontSize: 16,
);

/// purpose: the second line, muted.
TextStyle chatRowPreviewStyle(ThemeData theme) =>
    TextStyle(fontSize: 14, color: theme.colorScheme.onSurfaceVariant);

/// purpose: the time at the end of the name's line.
TextStyle chatRowTimeStyle(ThemeData theme) =>
    TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant);
