// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: chat_load_error
// PURPOSE: what a chat that could not be loaded shows in place of its
//   messages: what went wrong with a button to try again, or that the user
//   does not have this chat.
// END_AI_HEADER

import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

class ChatLoadError extends StatelessWidget {
  const ChatLoadError({
    required this.message,
    required this.onRetry,
    super.key,
  });

  /// What went wrong; null when the user does not have the chat.
  final String? message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final l10n = L10n.of(context);
    final text = message;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          BCIcon(BCIcons.alert, size: 48, color: colors.error),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Semantics(
              identifier: text == null ? ChatIds.roomUnavailable : null,
              child: Text(
                text ?? l10n.chatViewRoomUnavailable,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
            ),
          ),
          const SizedBox(height: 8),
          if (text != null)
            TextButton.icon(
              onPressed: onRetry,
              icon: const BCIcon(BCIcons.refresh, size: 16),
              label: Text(l10n.retry),
            ),
        ],
      ),
    );
  }
}
