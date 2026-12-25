// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_WRAPPERS

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds;
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/menu_sheet.dart';

extension BubbleWrappers on BCMessageBubbleInputs {
  /// Puts the bubble beside its avatar and wraps the row.
  Widget wrapRow(BuildContext context, {required L10n? l10n, required int searchMatches, required Widget avatarWidget, required Widget bubble}) {
    // Incoming: avatar beside the bubble; later messages of the same run keep
    // the bubble column aligned with a blank slot of the same width.
    var result = outgoing
        ? bubble
        : Padding(
            padding: const EdgeInsetsDirectional.only(start: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                grouped ? const SizedBox(width: 50) : avatarWidget,
                Flexible(child: bubble),
              ],
            ),
          );
    if (outgoing && event.status == BCEventStatus.error && onRetry != null) {
      result = Tooltip(
        message:
            l10n?.chatViewTapToRetrySendingTooltip ?? 'Tap to retry sending',
        child: result,
      );
    }
    if (onSelectableTap != null) {
      result = Tooltip(
        message: l10n?.chatViewTapToSelectTextTooltip ?? 'Tap to select text',
        triggerMode: TooltipTriggerMode.longPress,
        child: result,
      );
    }
    if (selected) {
      result = Tooltip(
        message: l10n?.chatViewSelectToCopyTooltip ?? 'Select to copy',
        child: result,
      );
    }
    if (isNew && !highlighted) {
      result = Tooltip(
        message: l10n?.chatViewNewMessageTooltip ?? 'New message',
        child: result,
      );
    }
    if (event.threadRoot != null) {
      result = Tooltip(
        message: event.threadRoot == event.id
            ? (l10n?.chatViewThreadStartTooltip ??
                  'This message is the start of a thread')
            : (l10n?.chatViewThreadPartTooltip ??
                  'This message is part of a thread'),
        child: result,
      );
    }
    final wrapped = searchHighlight == null || searchHighlight!.isEmpty
        ? result
        : Tooltip(
            message: searchMatches > 1
                ? (maybeL10n(context)?.messageSearchMatchedWithCountTooltip(searchHighlight!, searchMatches) ?? 'Matched search: $searchHighlight ($searchMatches matches)')
                : (maybeL10n(context)?.messageSearchMatchedTooltip(searchHighlight!) ?? 'Matched search: $searchHighlight'),
            triggerMode: TooltipTriggerMode.longPress,
            child: result,
          );
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.keyM &&
            HardwareKeyboard.instance.isControlPressed) {
          showActionSheet(context);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Semantics(
        identifier: ChatIds.messageBubble,
        container: true,
        child: wrapped,
      ),
    );
  }
}
