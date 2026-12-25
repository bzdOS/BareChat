// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_FOOTER

import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds, ChatKeys;
import 'package:barechat/barechat/ui/widgets/bubble/delivery.dart';
import 'package:barechat/barechat/ui/widgets/bubble/edit_history.dart';
import 'package:barechat/barechat/ui/widgets/bubble/facts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/time_hit.dart';

extension BubbleFooter on BCMessageBubbleInputs {
  /// Double-tap hint, "mentions you" and "pinned".
  List<Widget> footerBadges({required ThemeData theme, required L10n? l10n, required bool onlyEmoji}) => [
      if (!outgoing && onlyEmoji) ...[
        Text(
          l10n?.chatViewDoubleTapToReactHint ??
              'Double-tap to react',
          style: TextStyle(
            fontSize: BCTokens.sizeChip,
            color: theme
                .colorScheme
                .onSurfaceVariant
                .withValues(alpha: 0.6),
          ),
        ),
        const SizedBox(width: 4),
      ],
      if (mentionsMe) ...[
        const SizedBox(width: 4),
        Tooltip(
          message:
              l10n?.chatViewMentionsYouTooltip ??
              'This message mentions you',
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: BCTokens.space6,
              vertical: 1,
            ),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary
                  .withValues(alpha: 0.12),
              borderRadius:
                  BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BCIcon(
                  BCIcons.at,
                  size: 10,
                  color:
                      theme.colorScheme.primary,
                ),
                const SizedBox(width: 2),
                Flexible(
                  child: Text(
                    l10n?.chatViewMentionsYouLabel ??
                        'mentions you',
                    overflow:
                        TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: BCTokens.sizeChip,
                      fontWeight: FontWeight.w600,
                      color: theme
                          .colorScheme
                          .primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
      if (isPinned) ...[
        const SizedBox(width: 4),
        Tooltip(
          message:
              l10n?.chatViewPinnedInRoomTooltip ??
              'This message is pinned in the room',
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: BCTokens.space6,
              vertical: 1,
            ),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary
                  .withValues(alpha: 0.12),
              borderRadius:
                  BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BCIcon(
                  BCIcons.pin,
                  size: 10,
                  color:
                      theme.colorScheme.primary,
                ),
                const SizedBox(width: 2),
                Flexible(
                  child: Text(
                    l10n?.chatViewPinned ??
                        'Pinned',
                    overflow:
                        TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: BCTokens.sizeChip,
                      fontWeight: FontWeight.w600,
                      color: theme
                          .colorScheme
                          .primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
  ];

  /// The time line and its details.
  List<Widget> footerTime(BuildContext context, {required ThemeData theme, required Locale locale, required L10n? l10n, required String timeStr, required DateTime fullTs, required bool alwaysShowTimestamp, required String editedSuffix}) => [
      // REQ-THEME-019: was a bare GestureDetector —
      // reachable by mouse/touch only, invisible to
      // keyboard focus traversal despite being the only
      // way to reveal the full send time + message id.
      // Material + InkWell is focusable and Enter/Space-
      // activatable by default; the Semantics label
      // reuses the exact same detail string as the
      // nested Tooltip's `message` (REQ-PLAT-025's
      // "fold meaning into one message" approach, same
      // file), and the visible Column is wrapped in
      // ExcludeSemantics so its own Text/Tooltip
      // contributions don't duplicate into this node's
      // label.
      // The 48dp tap box (REQ-THEME-037) keeps its
      // semantics rect but not its layout height: its
      // 16dp time line centred in 48dp left an empty
      // band above and below it, making the bubble
      // nearly twice as tall as needed. heightFactor
      // 1/3 lays the row out at the time line's own
      // height; the node still measures 48.
      Align(
        heightFactor: 1 / 3,
        widthFactor: 1,
        child: TimeHitAnchor(child: Semantics(
        button: true,
        // The raw event ID is deliberately not
        // part of the spoken label; it stays in
        // the visual hover tooltip below.
        label:
            (outgoing
                ? l10n?.chatViewSentTimestampDetailsLabel(
                    fullTimestamp(
                          fullTs,
                          locale,
                        ) +
                        editedSuffix,
                  )
                : l10n?.chatViewReceivedTimestampDetailsLabel(
                    fullTimestamp(
                          fullTs,
                          locale,
                        ) +
                        editedSuffix,
                  )) ??
            '${outgoing ? 'Sent' : 'Received'} ${fullTimestamp(fullTs, locale) + editedSuffix}',
        hint:
            l10n?.chatViewTimestampDetailsHint ??
            'Tap to view details',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            // The 48dp tap box must not paint a grey
            // hover rectangle inside the bubble.
            hoverColor: BCTokens.light.transparent,
            onTap: () {
              final full = fullTs
                  .toString()
                  .substring(0, 16);
              final sender =
                  event.senderId != null
                  ? ' — ${shortSenderId(event.senderId!)}'
                  : '';
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(
                SnackBar(
                  content: Text(
                    '$full$editedSuffix$sender${event.isEdited ? ' · View edits' : ''}',
                  ),
                  duration: const Duration(
                    seconds: 2,
                  ),
                ),
              );
            },
            // REQ-THEME-037: this node measured 108x24 --
            // the status line is one small row of text, so its
            // tap area was 24 tall, half the 48dp minimum.
            // The InkWell sizes itself to this child, so
            // padding the child out grows the tap area; the
            // text keeps its own size.
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: 48,
                minHeight: 48,
              ),
              child: ExcludeSemantics(
                child: Column(
                  mainAxisSize:
                      MainAxisSize.min,
                  // Centred in the 48dp tap box so the
                  // time sits on the status icon's line.
                  mainAxisAlignment:
                      MainAxisAlignment.center,
                  crossAxisAlignment:
                      CrossAxisAlignment.end,
                  children: [
                    BCHoverTip(
                      message:
                          (outgoing
                              ? l10n?.chatViewSentTimestampTooltip(
                                  fullTimestamp(
                                        fullTs,
                                        locale,
                                      ) +
                                      editedSuffix,
                                  event.id,
                                )
                              : l10n?.chatViewReceivedTimestampTooltip(
                                  fullTimestamp(
                                        fullTs,
                                        locale,
                                      ) +
                                      editedSuffix,
                                  event.id,
                                )) ??
                          '${outgoing ? 'Sent' : 'Received'} ${fullTimestamp(fullTs, locale) + editedSuffix}\nID: ${event.id}',
                      // REQ-CHAT-027: Opacity (not a conditional
                      // omission) so the layout footprint, the
                      // Tooltip's own hover region and the
                      // enclosing GestureDetector's tap-to-reveal
                      // snackbar all still work identically when
                      // hidden — only the paint is suppressed.
                      child: Opacity(
                        opacity:
                            alwaysShowTimestamp
                            ? 1
                            : 0,
                        child: withSemanticsId(ChatIds.bcTimestampText, Text(
                          timeStr,
                          // REQ-L10N-003/REQ-SMALL-003: stable key
                          // so tests can target this specific
                          // (locale-sensitive) label without a
                          // fragile text-content heuristic.
                          key: ChatKeys.bcTimestampText,
                          style: TextStyle(
                            fontSize: BCTokens.sizeMeta,
                            // REQ-THEME-037/B4: the footer caption
                            // paints straight onto the outgoing
                            // bubble's own `primary` fill, where
                            // `onSurfaceVariant` is all but
                            // invisible (measured ~1.45:1) — use
                            // the role meant for content on
                            // `primary` there. Incoming bubbles
                            // keep `onSurfaceVariant` (their fill
                            // is `surfaceContainerHighest`).
                            color: outgoing
                                ? theme
                                      .colorScheme
                                      .onPrimary
                                : theme
                                      .colorScheme
                                      .onSurfaceVariant,
                          ),
                        )),
                      ),
                    ),
                    if (selected)
                      Padding(
                        padding:
                            const EdgeInsets.only(
                              top: 1,
                            ),
                        child: Text(
                          l10n?.chatViewSelectedLabel ??
                              'Selected',
                          style: TextStyle(
                            fontSize: BCTokens.sizeChip,
                            color: theme
                                .colorScheme
                                .onSurfaceVariant
                                .withValues(
                                  alpha: 0.7,
                                ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        )),
      ),
  ];

  /// Lock, self-destruct timer, edited, search result, deleted by sender.
  List<Widget> footerMarks(BuildContext context, {required ThemeData theme, required Locale locale, required L10n? l10n, required String? editTimeTooltip, required DateTime? selfDestructAt}) => [
      // Encryption indicator: small and quiet, on the
      // time's own line.
      if (notEncrypted) ...[
        BCIcon(BCIcons.lockOpen, size: 10, color: theme.colorScheme.error),
        const SizedBox(width: BCTokens.space2),
        withSemanticsId(
          ChatIds.unencryptedMark,
        Text(
          l10n?.messageArrivedUnencrypted ?? 'Not encrypted',
          style: TextStyle(
            fontSize: BCTokens.sizeMeta,
            color: theme.colorScheme.error,
          ),
        ),
        ),
        const SizedBox(width: BCTokens.space4),
      ],
      if (encrypted) ...[
        Tooltip(
          message:
              l10n?.chatViewEncryptedTooltip ??
              'This message is encrypted end-to-end',
          child: BCIcon(
            BCIcons.lock,
            size: 10,
            semanticLabel:
                l10n?.encrypted ?? 'Encrypted',
            // On an outgoing bubble the fill is
            // `primary`; content there uses `onPrimary`.
            color: outgoing
                ? theme.colorScheme.onPrimary
                : theme
                      .colorScheme
                      .onSurfaceVariant,
          ),
        ),
        const SizedBox(width: 4),
      ],
      // REQ-E2EE-010: visible countdown while a
      // self-destruct timer is armed on this message
      // and it hasn't expired yet — see
      // BCEvent.selfDestructContentKey for the
      // client-side convention behind it. Recomputes
      // live because ChatController's expiry ticker
      // calls notifyListeners() every second while any
      // loaded message carries a timer.
      if (selfDestructAt != null &&
          !event.isSelfDestructExpiredAt(
            DateTime.now(),
          )) ...[
        const SizedBox(width: 4),
        Tooltip(
          message:
              l10n?.chatViewDisappearsAtTooltip(
                fullTimestamp(
                  selfDestructAt,
                  locale,
                ),
              ) ??
              'Disappears at ${fullTimestamp(selfDestructAt, locale)} — '
                  'client-side timer, not a server-enforced guarantee',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.timer_outlined,
                size: 11,
                color: theme.colorScheme.error
                    .withValues(alpha: 0.8),
              ),
              const SizedBox(width: 2),
              Flexible(
                child: Text(
                  selfDestructLabel(
                    selfDestructAt,
                    DateTime.now(),
                  ),
                  overflow:
                      TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: BCTokens.sizeChip,
                    color: theme.colorScheme.error
                        .withValues(alpha: 0.8),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
      if (event.isEdited) ...[
        const SizedBox(width: 4),
        Tooltip(
          message: editTimeTooltip != null
              ? (l10n?.chatViewEditedAtTooltip(
                      editTimeTooltip,
                    ) ??
                    'This message was edited at $editTimeTooltip')
              : (l10n?.chatViewEditedTooltip ??
                    'This message was edited'),
          // The 48dp tap box is laid out at the line's own height, like
          // the time's; TimeHitSurface restores the hits around it.
          child: Align(
            heightFactor: 1 / 3,
            widthFactor: 1,
            child: TimeHitAnchor(child: Semantics(
              identifier: ChatIds.xEditHistoryOpen,
              child: InkWell(
                key: ChatKeys.xEditHistoryOpen,
                hoverColor: BCPalette.of(context).transparent,
                onTap: () => showEditHistoryDialog(context, event),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      BCIcon(
                        BCIcons.pencil,
                        size: BCTokens.sizeMeta,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 2),
                      Flexible(
                        child: Text(
                          l10n?.chatViewEditedTag ?? 'edited',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: BCTokens.sizeMeta,
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )),
          ),
        ),
      ],
      if (searchHighlight != null &&
          searchHighlight!.isNotEmpty) ...[
        const SizedBox(width: 4),
        // The visible Text below already states this
        // badge's meaning, so no Tooltip is needed on
        // top of it (a Tooltip repeating a visible
        // label is redundant, not additive).
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: BCTokens.space6,
            vertical: 1,
          ),
          decoration: BoxDecoration(
            color: theme
                .colorScheme
                .surfaceContainerHigh,
            borderRadius: BorderRadius.circular(
              8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              BCIcon(
                BCIcons.search,
                size: 10,
                color: theme
                    .colorScheme
                    .onSurfaceVariant,
              ),
              const SizedBox(width: 2),
              Flexible(
                child: Text(
                  l10n?.chatViewSearchResultBadge ??
                      'Search result',
                  overflow:
                      TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: BCTokens.sizeChip,
                    color: theme
                        .colorScheme
                        .onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
      if (!outgoing && event.isRemoteDeleted) ...[
        const SizedBox(width: 4),
        Tooltip(
          message:
              l10n?.chatViewDeletedBySenderLabel ??
              'The sender deleted this on their side',
          child: BCIcon(
            BCIcons.x,
            size: 12,
            semanticLabel:
                l10n?.chatViewDeletedBySenderLabel ??
                'The sender deleted this on their side',
            color: theme.colorScheme.error,
          ),
        ),
        const SizedBox(width: 4),
        // The icon above already says it to a screen reader.
        ExcludeSemantics(
          child: Text(
            l10n?.chatViewDeletedBySenderLabel ??
                'The sender deleted this on their side',
            style: TextStyle(
              fontSize: BCTokens.sizeMeta,
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.error,
            ),
          ),
        ),
      ],
  ];

  /// The footer row of a bubble.
  Widget messageFooter(BuildContext context, {required ThemeData theme, required Locale locale, required L10n? l10n, required String timeStr, required DateTime fullTs, required bool alwaysShowTimestamp, required String editedSuffix, required String? editTimeTooltip, required DateTime? selfDestructAt, required bool onlyEmoji}) {
    final marks = footerMarks(context, theme: theme, locale: locale, l10n: l10n, editTimeTooltip: editTimeTooltip, selfDestructAt: selfDestructAt);
    return Padding(
        // B5: the footer row (timestamp + status
        // icons) of a media bubble is inset the
        // same way as the caption texts below the
        // image, so it doesn't hug the bubble's
        // left/right edge at the old 2px padding.
        padding: EdgeInsets.only(
          top: BCTokens.space2,
          left: isImage ? BCTokens.space8 : 0,
          right: isImage ? BCTokens.space8 : 0,
        ),
        child: Wrap(
          // A Row overflowed on narrow screens (lock + caption + time + status);
          // Wrap breaks the footer onto a second line instead.
          alignment: WrapAlignment.end,
          crossAxisAlignment:
              WrapCrossAlignment.center,
          children: [
            ...footerBadges(theme: theme, l10n: l10n, onlyEmoji: onlyEmoji),
            ...marks,
            if (marks.isNotEmpty && marks.last is! SizedBox) const SizedBox(width: 4),
            ...footerTime(context, theme: theme, locale: locale, l10n: l10n, timeStr: timeStr, fullTs: fullTs, alwaysShowTimestamp: alwaysShowTimestamp, editedSuffix: editedSuffix),
            ...deliveryMarks(theme: theme, l10n: l10n),
          ],
        ),
      );
  }
}
