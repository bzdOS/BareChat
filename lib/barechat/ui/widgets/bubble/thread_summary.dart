// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_THREAD_SUMMARY

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

extension BubbleThreadSummary on BCMessageBubbleInputs {
  /// Thread summary under a root message.
  List<Widget> threadSection({required ThemeData theme, required Locale locale, required L10n? l10n}) => [
      // REQ-CHAT-058: "N replies" opens the thread view;
      // shown for any root that already has thread replies
      // grouped/indicated right here in the main timeline.
      if (threadReplyCount > 0 &&
          onOpenThread != null)
        Padding(
          padding: const EdgeInsets.only(top: BCTokens.space4),
          child: Semantics(
            button: true,
            label:
                (l10n?.countReplies(
                      threadReplyCount,
                    ) ??
                    '$threadReplyCount replies') +
                (threadUnreadCount > 0 && l10n != null
                    ? ', ${l10n.threadSummaryUnread(threadUnreadCount)}'
                    : ''),
            child: InkWell(
              onTap: onOpenThread,
              borderRadius: BorderRadius.circular(8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  BCIcon(
                    BCIcons.thread,
                    size: 13,
                    color: outgoing
                        ? theme.colorScheme.onPrimary
                              .withValues(alpha: 0.85)
                        : theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                    (l10n?.countReplies(
                              threadReplyCount,
                            ) ??
                            (threadReplyCount == 1
                                ? '1 reply'
                                : '$threadReplyCount replies')) +
                        (threadLastReply == null
                            ? ''
                            : ' \u00b7 ${fullTimestamp(DateTime.fromMillisecondsSinceEpoch(threadLastReply!.originServerTs).toLocal(), locale)}') +
                        (threadLastReply == null ||
                                (threadLastReply!
                                            .body ??
                                        '')
                                    .isEmpty
                            ? ''
                            : ' \u00b7 ${threadLastReplySenderName ?? threadLastReply!.senderName ?? threadLastReply!.senderId ?? ''}: ${threadLastReply!.body!.split('\n').first}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: BCTokens.sizeMeta,
                      fontWeight: FontWeight.w600,
                      color: outgoing
                          ? theme
                                .colorScheme
                                .onPrimary
                                .withValues(
                                  alpha: 0.85,
                                )
                          : theme.colorScheme.primary,
                    ),
                  ),
                  ),
                  if (threadUnreadCount > 0 && l10n != null)
                    Container(
                      margin: const EdgeInsets.only(
                        left: BCTokens.space6,
                      ),
                      padding:
                          const EdgeInsets.symmetric(
                            horizontal: BCTokens.space6,
                            vertical: 1,
                          ),
                      decoration: BoxDecoration(
                        color: theme
                            .colorScheme
                            .primary,
                        borderRadius:
                            BorderRadius.circular(8),
                      ),
                      child: Text(
                        l10n.threadSummaryUnread(
                          threadUnreadCount,
                        ),
                        style: TextStyle(
                          fontSize: BCTokens.sizeChip,
                          color: theme
                              .colorScheme
                              .onPrimary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
  ];
}
