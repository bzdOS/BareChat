// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show withSemanticsId;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

/// A state event in the timeline: one quiet line in the middle, no bubble.
class BCServiceLine extends StatelessWidget {
  const BCServiceLine({super.key, required this.event});

  final BCEvent event;

  @override
  Widget build(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    if (l10n == null) return const SizedBox.shrink();
    final text = switch (event.serviceKind) {
      BCServiceKind.encryption => l10n.serviceEncryptionEnabled,
      BCServiceKind.membership => l10n.serviceMembershipChanged,
      BCServiceKind.created => l10n.serviceRoomCreated,
      BCServiceKind.settings => l10n.serviceRoomChanged,
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: BCTokens.space12,
          vertical: BCTokens.space4,
        ),
        child: withSemanticsId(
          ChatIds.serviceLine,
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: BCTokens.sizeMeta,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// The line above which the messages are not encrypted.
class BCEncryptionDivider extends StatelessWidget {
  const BCEncryptionDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    final rule = Expanded(
      child: Container(height: 1, color: color.withValues(alpha: 0.4)),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: BCTokens.space12,
        vertical: BCTokens.space4,
      ),
      // The words take their own width, the two rules share the rest.
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            rule,
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.maxWidth - BCTokens.space12 * 4,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: BCTokens.space8,
                ),
                child: withSemanticsId(
                  ChatIds.encryptionDivider,
                  Text(
                    Localizations.of<L10n>(context, L10n)?.encryptionDivider ??
                        '',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: BCTokens.sizeMeta, color: color),
                  ),
                ),
              ),
            ),
            rule,
          ],
        ),
      ),
    );
  }
}
