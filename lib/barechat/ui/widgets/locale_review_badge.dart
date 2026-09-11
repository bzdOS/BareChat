// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_LOCALE_REVIEW_BADGE
/// purpose: Visible marker in the Language picker distinguishing a
///   translation nobody has reviewed from one a human has actually read
///   (REQ-L10N-005).
/// intent: Every locale now translates 100% of the template's keys, so a
///   completeness percentage would print "100%" for a machine-translated,
///   never-reviewed locale exactly as it would for a carefully checked one
///   -- telling the user nothing. What this renders instead is
///   [localeReviewStatus]: nothing for a reviewed locale, a small
///   "Unreviewed" tag (with a tooltip explaining why) for one that is not.
/// END_LOCALE_REVIEW_BADGE
import 'package:barechat/barechat/features/locale_review_status.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

/// Renders next to a locale's native name in the Language picker. Empty
/// (zero-size, not just invisible -- so it never affects layout or trips a
/// finder looking for the absence of a badge) for anything at or above
/// [LocaleReviewStatus.communityReviewed]; a compact "Unreviewed" tag,
/// wrapped in a [Tooltip] explaining what that means, for anything still at
/// [LocaleReviewStatus.unreviewed].
class LocaleReviewBadge extends StatelessWidget {
  const LocaleReviewBadge({super.key, required this.locale});

  final Locale locale;

  @override
  Widget build(BuildContext context) {
    if (localeReviewStatus(locale) != LocaleReviewStatus.unreviewed) {
      return const SizedBox.shrink();
    }
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Tooltip(
        message: l10n.userSettingsLanguageUnreviewedTooltip,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: theme.colorScheme.errorContainer,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            l10n.userSettingsLanguageUnreviewedBadge,
            // No explicit fontSize: labelSmall's own M3 default (11px) reads
            // fine at this badge's size, and a bare numeric literal here is
            // exactly what scripts/check_static_ui_lint.py's hardcoded_style
            // finding flags in a file that already opted into theme tokens.
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onErrorContainer,
            ),
          ),
        ),
      ),
    );
  }
}
