// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_REACTIONS

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_float.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/barechat/ui/widgets/emoji_picker.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds;
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';

/// Fallback defaults for the "Quick reactions" row, used to backfill a
/// new user's still-empty usage history — see [quickReactions]
/// (REQ-EMOJI-001).
const _quickReactionsFallback = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

Map<String, int> _aggregateReactions(List<BCEvent> reactions) {
  final counts = <String, int>{};
  for (final r in reactions) {
    final key = r.content?['m.relates_to']?['key']?.toString() ?? '?';
    counts[key] = (counts[key] ?? 0) + 1;
  }
  return counts;
}

const int _maxVisibleReactions = 6;

/// Tooltip for a reaction chip: the sender for a single reaction, or
/// 'reactor1, reactor2 and N others reacted `key`' when more reacted.
String _reactionTooltip(
  L10n? l10n,
  List<BCEvent> reactions,
  String key,
  int count,
) {
  final names = <String>[];
  for (final r in reactions) {
    if (r.content?['m.relates_to']?['key']?.toString() != key) continue;
    final sender = r.senderId;
    if (sender == null) continue;
    final name = shortSenderId(sender);
    if (!names.contains(name)) names.add(name);
    if (names.length >= 2) break;
  }
  if (count <= 1) {
    return names.isEmpty
        ? key
        : (l10n?.messageBubbleReactionBy1(names.first, key) ??
              '${names.first} reacted $key');
  }
  if (names.length < 2) {
    final name = names.isEmpty ? '' : names.first;
    return name.isEmpty
        ? key
        : (l10n?.messageBubbleReactionByCount(name, key, count) ??
              '$name reacted $key ×$count');
  }
  if (count == 2) {
    return l10n?.messageBubbleReactionBy2(names[0], names[1], key) ??
        '${names[0]} and ${names[1]} reacted $key';
  }
  final others = count - names.length;
  final plural = others == 1 ? 'other' : 'others';
  return l10n?.messageBubbleReactionByMany(names[0], names[1], others, key) ??
      '${names[0]}, ${names[1]} and $others $plural reacted $key';
}

extension BubbleReactions on BCMessageBubbleInputs {
  /// REQ-EMOJI-001/REQ-EMOJI-019: the long-press "Quick reactions" row —
  /// leads with content-based suggestions for *this* message
  /// (`event.caption`/`event.body`), backfilled by how often this user has
  /// actually reacted with each emoji, not a fixed list.
  List<String> get quickReactions => withContextualReactions(
    event.caption ?? event.body,
    AppState().frequentReactions(_quickReactionsFallback, take: 6),
    take: 6,
  );

  List<Widget> _buildReactionChips(BuildContext context, ThemeData theme) {
    final myId = BareChatBackend().userId;
    final aggregated = _aggregateReactions(reactions);
    final visible = aggregated.entries.take(_maxVisibleReactions).toList();
    final chips = <Widget>[
      for (final entry in visible)
        _reactionChip(
          context,
          theme,
          entry.key,
          entry.value,
          onReact,
          myId != null &&
              reactions.any(
                (r) =>
                    r.senderId == myId &&
                    r.content?['m.relates_to']?['key']?.toString() == entry.key,
              ),
        ),
    ];
    final hidden = aggregated.length - visible.length;
    if (hidden > 0) chips.add(_moreReactionChip(context, theme, hidden));
    final total = aggregated.values.fold(0, (a, b) => a + b);
    if (total > 3) {
      chips.add(_totalReactionChip(context, theme, total, aggregated.length));
    }
    return chips;
  }

  Widget _reactionChip(
    BuildContext context,
    ThemeData theme,
    String key,
    int count,
    void Function(String)? onReact,
    bool isMine,
  ) {
    final l10n = Localizations.of<L10n>(context, L10n);
    // one's own reaction is "You", never one's own name beside it
    final myId = BareChatBackend().userId;
    final others = [
      for (final r in reactions)
        if (r.senderId != myId) r,
    ];
    final rest = isMine
        ? _reactionTooltip(l10n, others, key, count - 1)
        : _reactionTooltip(l10n, reactions, key, count);
    final tooltip = !isMine
        ? rest
        : count <= 1
        ? (l10n?.messageBubbleReactionBy1(l10n.you, key) ?? 'You reacted $key')
        : (l10n?.messageBubbleReactionYouAnd(rest) ?? 'You and $rest');
    final chip = Container(
      constraints: const BoxConstraints(minWidth: 28),
      padding: const EdgeInsets.symmetric(horizontal: BCTokens.space6, vertical: BCTokens.space2),
      decoration: BoxDecoration(
        color: isMine
            ? BCPalette.of(context).accSoft
            : BCPalette.of(context).sur2,
        border: Border.all(
          color: isMine ? theme.colorScheme.primary : BCPalette.of(context).bd,
        ),
        borderRadius: BorderRadius.circular(BCTokens.radiusInput),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              key,
              maxLines: 1,
              overflow: TextOverflow.visible,
              style: TextStyle(
                fontSize: key.length > 2 ? 11 : 13,
                fontFamily:
                    key.length > 2 &&
                        !key.contains(
                          RegExp(r'[\u{1F600}-\u{1F9FF}]', unicode: true),
                        )
                    ? BCTokens.fontMono
                    : null,
                color: isMine ? theme.colorScheme.primary : null,
              ),
            ),
          ),
          if (count > 1 || isMine) ...[
            const SizedBox(width: 2),
            Text(
              count > 99 ? '99+' : '$count',
              style: TextStyle(
                fontSize: BCTokens.sizeMeta,
                fontWeight: FontWeight.w600,
                color: isMine ? theme.colorScheme.primary : null,
              ),
            ),
          ],
        ],
      ),
    );
    // FC #3314: the chip body toggles the reaction on tap, same as the
    // double-tap shortcut, whenever a reaction callback is wired up. A
    // long-press copies the emoji key so it can be reused elsewhere.
    // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/touch
    // only, invisible to keyboard focus traversal. Material + InkWell is
    // focusable and Enter/Space-activatable by default (firing `onTap`, the
    // primary toggle action; the long-press copy shortcut stays mouse/
    // touch-only, same tradeoff as the link/mention spans above). `chip`'s
    // own emoji/count Text is excluded from semantics so it doesn't
    // duplicate into this node's label.
    final total = _aggregateReactions(
      reactions,
    ).values.fold<int>(0, (a, b) => a + b);
    final longPressCopy =
        l10n?.messageBubbleReactionLongPressCopy ?? 'long-press to copy';
    final fullLabel = onReact != null
        ? '$tooltip — ${l10n?.chatViewReactionsCount(total) ?? (total == 1 ? '1 reaction' : '$total reactions')} — ${l10n?.chatViewTapReactionToToggleHint ?? 'tap to toggle'} · $longPressCopy'
        : '$tooltip — $longPressCopy';
    final body = Semantics(
      identifier: ChatIds.reactionChip,
      button: true,
      label: fullLabel,
      selected: isMine,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onReact != null ? () => toggleReaction(context, key) : null,
          onLongPress: () {
            bcHapticFeedback(); // REQ-PLAT-020
            Clipboard.setData(ClipboardData(text: key));
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewReactionCopiedMessage ?? 'Reaction copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
          },
          child: ExcludeSemantics(child: chip),
        ),
      ),
    );
    // BCHoverTip, not Tooltip: a Tooltip's own semantics merged the same
    // sentence into the enclosing bubble node as its `tooltip`, and its
    // overlay text became a second node while hovered, so a reader got the
    // toggle hint two or three times. The chip node above already carries it.
    return BCHoverTip(message: fullLabel, child: body);
  }

  Widget _moreReactionChip(BuildContext context, ThemeData theme, int hidden) {
    final l10n = Localizations.of<L10n>(context, L10n);
    // REQ-THEME-019: was a bare GestureDetector — see the reaction chip
    // above for the full rationale.
    return Tooltip(
      message: l10n?.chatViewShowAllReactionsTooltip ?? 'Show all reactions',
      child: Semantics(
        button: true,
        label:
            l10n?.chatViewShowAllReactionsLabel(hidden) ??
            'Show all reactions ($hidden more)',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => showReactionPicker(context),
            child: Container(
              constraints: const BoxConstraints(minWidth: 28),
              padding: const EdgeInsets.symmetric(horizontal: BCTokens.space6, vertical: BCTokens.space2),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(10),
              ),
              child: ExcludeSemantics(
                child: Text(
                  l10n?.messageBubbleReactionsMoreChip(hidden) ??
                      '+$hidden more',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: BCTokens.sizeMeta),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _totalReactionChip(
    BuildContext context,
    ThemeData theme,
    int total,
    int distinct,
  ) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final reactionLabel = total == 1 ? 'reaction' : 'reactions';
    final message = distinct == 1
        ? (l10n?.messageBubbleReactionsTotalOneEmoji(total) ??
              'This message has $total $reactionLabel on 1 emoji')
        : (l10n?.messageBubbleReactionsTotalManyEmoji(total, distinct) ??
              'This message has $total $reactionLabel across $distinct emoji');
    return Tooltip(
      message: message,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: BCTokens.space6, vertical: BCTokens.space2),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          'Σ $total',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: BCTokens.sizeChip,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  void toggleReaction(BuildContext context, String emoji) {
    final myId = BareChatBackend().userId;
    final alreadyReacted =
        myId != null &&
        reactions.any(
          (r) =>
              r.senderId == myId &&
              r.content?['m.relates_to']?['key']?.toString() == emoji,
        );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            alreadyReacted
                ? (maybeL10n(context)?.messageReactionRemoved ?? 'Reaction removed')
                : (maybeL10n(context)?.messageReactionAdded ?? 'Reaction added'),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    BCHoverFloat.dismiss(context);
    onReact(emoji);
  }

  void showReactionPicker(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: BCEmojiPicker(
          reactionsOnly: true,
          // REQ-EMOJI-019: lets the picker's top row lead with suggestions
          // based on what this message actually says.
          reactingToBody: event.caption ?? event.body,
          onSelected: (emoji) {
            Navigator.pop(ctx);
            toggleReaction(context, emoji);
          },
        ),
      ),
    );
  }

  /// Reaction chips under the body.
  List<Widget> reactionsSection(BuildContext context, {required ThemeData theme}) => [
      if (reactions.isNotEmpty && !event.redacted)
        Padding(
          padding: const EdgeInsets.only(top: BCTokens.space4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment:
                CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 4,
                runSpacing: 2,
                children: _buildReactionChips(
                  context,
                  theme,
                ),
              ),
            ],
          ),
        ),
  ];
}
