// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_DELIVERY

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds, ChatKeys;
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/status_icon.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

extension BubbleDelivery on BCMessageBubbleInputs {
  /// Send state, retry and cancel upload of an own message.
  List<Widget> deliveryMarks({required ThemeData theme, required L10n? l10n}) => [
      if (outgoing) ...[
        const SizedBox(width: 4),
        withTooltipBoundary(Tooltip(
          message:
              l10n?.chatViewSendStatusTooltip ??
              'Send status',
          // REQ-THEME-019: was a bare GestureDetector —
          // see the timestamp fix above for the full
          // rationale.
          child:
              event.status ==
                      BCEventStatus.error &&
                  onRetry != null
              ? Semantics(
                  button: true,
                  identifier: ChatIds.messageRetry,
                  label:
                      l10n?.chatViewNotSentTapToRetry ??
                      'Not sent — tap to retry',
                  child: Material(
                    type: MaterialType
                        .transparency,
                    child: InkWell(
                      onTap: onRetry,
                      child: ExcludeSemantics(
                        child: Tooltip(
                          message:
                              l10n?.chatViewNotSentTapToRetry ??
                              'Not sent — tap to retry',
                          child: StatusIcon(
                            event.status,
                            color: theme.colorScheme.onPrimary,
                            delivery: deliveryState,
                            deleted: event.isRemoteDeleted,
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              : StatusIcon(event.status, color: theme.colorScheme.onPrimary, delivery: deliveryState, deleted: event.isRemoteDeleted),
        )),
        if (event.status ==
            BCEventStatus.sending) ...[
          const SizedBox(width: 3),
          Tooltip(
            message:
                l10n?.chatViewSendingMessageTooltip ??
                'Sending this message...',
            child: Text(
              l10n?.chatViewSendingLabel ??
                  'Sending...',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: BCTokens.sizeChip,
                color: theme
                    .colorScheme
                    .onSurfaceVariant
                    .withValues(alpha: 0.6),
              ),
            ),
          ),
        ],
        if (event.status ==
                BCEventStatus.error &&
            onRetry != null) ...[
          const SizedBox(width: 3),
          // Visible Text already states this, so no
          // Tooltip on top of it (would just repeat
          // the same words).
          // The words say "tap", so they take it themselves: left
          // to the bubble, the selection area around it wins the
          // tap. The icon is the button assistive technology gets.
          Semantics(
            identifier: ChatIds.messageRetryWords,
            // The icon carries the label; the words would say it twice.
            child: ExcludeSemantics(
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: ChatKeys.messageRetryWords,
                  onTap: onRetry,
                  canRequestFocus: false,
                  excludeFromSemantics: true,
                  child: Text(
                    l10n?.chatViewNotSentTapToRetry ??
                        'Not sent — tap to retry',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: BCTokens.sizeChip,
                      color: theme.colorScheme.error
                          .withValues(alpha: 0.9),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        // REQ-CHAT-064/065: distinct from "Not sent —
        // tap to retry" (BCEventStatus.error) on
        // purpose — this message hasn't been given up
        // on, it's durably queued and will keep being
        // retried automatically once the network is
        // back, so no retry affordance is offered here.
        if (event.status ==
            BCEventStatus.queued) ...[
          const SizedBox(width: 3),
          Semantics(
            container: true,
            tooltip:
                l10n?.chatViewWaitingToSendTooltip ??
                'Waiting for a connection — will send automatically',
            child: Tooltip(
              message:
                  l10n?.chatViewWaitingToSendTooltip ??
                  'Waiting for a connection — will send automatically',
              excludeFromSemantics: true,
              child: Text(
                l10n?.chatViewWaitingToSend ??
                    'Waiting to send…',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: BCTokens.sizeChip,
                  color: theme
                      .colorScheme
                      .onSurfaceVariant
                      .withValues(alpha: 0.6),
                ),
              ),
            ),
          ),
        ],
        // START_CANCEL_UPLOAD_CONTROL
        // purpose: A small X on an own attachment bubble that is still uploading or queued.
        // intent: Tapping it takes the send back before it reaches the room (the core
        //   removes it from the send queue); see ChatController.cancelUpload.
        if (onCancelUpload != null &&
            (event.status == BCEventStatus.sending ||
                event.status == BCEventStatus.queued)) ...[
          const SizedBox(width: 3),
          Semantics(
            container: true,
            child: withSemanticsIdAndTooltip(
              ChatIds.cancelUpload,
              l10n?.chatViewCancelUpload ?? 'Cancel upload',
              Material(
                type: MaterialType.transparency,
                child: InkResponse(
                  key: ChatKeys.cancelUpload,
                  onTap: onCancelUpload,
                  radius: 14,
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: BCIcon(
                      BCIcons.x,
                      size: 14,
                      semanticLabel: l10n?.chatViewCancelUpload ?? 'Cancel upload',
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        // END_CANCEL_UPLOAD_CONTROL
      ],
  ];
}
