// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_STATUS_ICON

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds, ChatKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

class StatusIcon extends StatelessWidget {
  final BCEventStatus status;

  /// Paint colour; the icon sits on the outgoing bubble's own fill.
  final Color? color;
  final BCDeliveryState delivery;

  /// local-history: the other side deleted this message; the tick becomes a cross.
  final bool deleted;
  const StatusIcon(
    this.status, {
    super.key,
    this.color,
    this.delivery = BCDeliveryState.sent,
    this.deleted = false,
  });
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    if (deleted && status == BCEventStatus.sent) {
      final label =
          l10n?.chatViewDeletedBySenderLabel ??
          'The sender deleted this on their side';
      return withSemanticsId(ChatIds.xTickDeleted, BCIcon(
        BCIcons.x,
        key: ChatKeys.xTickDeleted,
        size: 12,
        semanticLabel: label,
        color: theme.colorScheme.error,
      ));
    }
    switch (status) {
      // A static mark, not an indeterminate spinner: a send can sit here for
      // as long as the network is away (an upload offline stays `sending`),
      // and an endless spinner keeps the app drawing frames all that time.
      case BCEventStatus.sending:
        return BCIcon(
          BCIcons.arrowU,
          size: 12,
          color: color ?? theme.colorScheme.onSurfaceVariant,
        );
      case BCEventStatus.error:
        return BCIcon(
          BCIcons.alert,
          size: 12,
          color: theme.colorScheme.error,
        );
      case BCEventStatus.sent:
        if (delivery == BCDeliveryState.sent) {
          return withSemanticsId(ChatIds.xTickSent, BCIcon(
            BCIcons.check,
            key: ChatKeys.xTickSent,
            size: 12,
            semanticLabel: l10n?.chatViewTickSentLabel ?? 'Sent',
            color: color ?? theme.colorScheme.onSurfaceVariant,
          ));
        }
        final read = delivery == BCDeliveryState.read;
        return withSemanticsId(read ? ChatIds.xTickRead : ChatIds.xTickDelivered, BCIcon(
          BCIcons.checks,
          key: read ? ChatKeys.xTickRead : ChatKeys.xTickDelivered,
          size: 12,
          semanticLabel: read
              ? (l10n?.chatViewTickReadLabel ?? 'Read')
              : (l10n?.chatViewTickDeliveredLabel ??
                    'Delivered to the other side'),
          color: read
              ? BCPalette.of(context).blue
              : (color ?? theme.colorScheme.onSurfaceVariant),
        ));
      // REQ-CHAT-064/065: durably queued (matrix-sdk's own persisted send
      // queue), not yet confirmed — will keep retrying on its own, so this
      // is deliberately NOT the error icon (that would say "gave up", which
      // isn't true here).
      case BCEventStatus.queued:
        return BCIcon(
          BCIcons.clock,
          size: 12,
          color: color ?? theme.colorScheme.onSurfaceVariant,
        );
    }
  }
}
