// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_POLL_BODY

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/poll_view.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';

extension BubblePollBody on BCMessageBubbleInputs {
  /// An m.poll.start message.
  Widget pollBody(BuildContext context, {required ThemeData theme}) =>
      Column(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(
              bottom: BCTokens.space4,
            ),
            child: Text(
              (maybeL10n(context)?.messagePollBy(shortSenderId(event.senderId ?? '')) ?? 'Poll by ${shortSenderId(event.senderId ?? '')}'),
              style: TextStyle(
                fontSize: BCTokens.sizeMeta,
                color: outgoing
                    ? theme.colorScheme.onPrimary
                          .withValues(alpha: 0.7)
                    : theme
                          .colorScheme
                          .onSurfaceVariant,
              ),
            ),
          ),
          BCPollView(
            content: event.content ?? {},
            onVote: (a) => onPollVote?.call(a),
          ),
        ],
      );
}
