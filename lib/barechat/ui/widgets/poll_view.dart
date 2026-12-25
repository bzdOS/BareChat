// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_POLL_VIEW
/// purpose: Matrix polls (MSC3381) — display m.poll.start events as interactive polls.
// END_POLL_VIEW
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';

class BCPollView extends StatelessWidget {
  final Map<String, dynamic> content;
  final String? selectedAnswer;
  final void Function(String) onVote;

  const BCPollView({
    super.key,
    required this.content,
    this.selectedAnswer,
    required this.onVote,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final question = content['question']?['body']?.toString() ?? 'Poll';
    final answers =
        (content['answers'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.poll_outlined,
                size: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Text(
                (maybeL10n(context)?.pollBadgeLabel ?? 'Poll'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(question, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          ...answers.map((a) {
            final id = a['id']?.toString() ?? '';
            final text = a['body']?.toString() ?? '';
            final selected = id == selectedAnswer;
            final count = a['count'] ?? a['votes'];
            return Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: OutlinedButton(
                style: selected
                    ? OutlinedButton.styleFrom(
                        backgroundColor: theme.colorScheme.primaryContainer,
                      )
                    : null,
                onPressed: () => onVote(id),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: Text(text)),
                    if (count != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        '$count',
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}
