// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_READ_MARKER

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).

class BCReadMarkerDivider extends StatelessWidget {
  const BCReadMarkerDivider({super.key});
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    return Tooltip(
      message:
          l10n?.chatViewReadUpToTooltip ??
          'You have read up to this message — messages above are already read',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: BCTokens.space12, vertical: BCTokens.space4),
        child: Row(
          children: [
            Expanded(
              child: Container(
                height: 1,
                color: theme.colorScheme.primary.withValues(alpha: 0.4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: BCTokens.space8),
              child: Text(
                l10n?.readUpToHere ?? 'read up to here',
                style: TextStyle(
                  fontSize: BCTokens.sizeMeta,
                  color: theme.colorScheme.primary.withValues(alpha: 0.6),
                ),
              ),
            ),
            Expanded(
              child: Container(
                height: 1,
                color: theme.colorScheme.primary.withValues(alpha: 0.4),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
