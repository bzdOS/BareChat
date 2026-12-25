// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_DAY_DIVIDER
// purpose: The pill that names the day between two messages.
// intent: One widget for the timeline and the thread view, so a message's time
//   of day is never shown without its day.
// contract: BCDayDivider(timestampMs) labels the local day of the timestamp:
//   today, yesterday, or day.month.year.
// END_DAY_DIVIDER
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/config/themes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';

class BCDayDivider extends StatelessWidget {
  final int timestampMs;

  const BCDayDivider({super.key, required this.timestampMs});

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(day).inDays;
    final l10n = L10n.of(context);
    final isToday = diff == 0;
    final label = isToday
        ? l10n.today
        : diff == 1
        ? l10n.yesterday
        : '${dt.day}.${dt.month}.${dt.year}';
    // REQ-THEME-022: same "is this a large desktop monitor" signal
    // themes.dart already uses to grow the AppBar for wide layouts
    // (FluffyThemes.isColumnMode, lib/config/themes.dart:22-23,115) — this
    // floating day-divider pill was a fixed 11px/12px regardless of screen
    // size, which reads small on a big monitor. Mobile/narrow layouts keep
    // the exact previous sizing.
    final wide = FluffyThemes.isColumnMode(context);
    // Says which day and nothing more: no action, so no button and no arrow.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: Tooltip(
          message: MaterialLocalizations.of(context).formatFullDate(dt),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: EdgeInsets.symmetric(
              horizontal: wide ? 12 : 10,
              vertical: wide ? 4 : 3,
            ),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(BCTokens.radiusRow),
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: wide ? 13 : 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
