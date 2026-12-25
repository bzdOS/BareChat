// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_MENU_SHEET

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds;
import 'package:barechat/barechat/ui/widgets/bubble/body_style.dart';
import 'package:barechat/barechat/ui/widgets/bubble/facts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/menu_media_tiles.dart';
import 'package:barechat/barechat/ui/widgets/bubble/menu_message_tiles.dart';
import 'package:barechat/barechat/ui/widgets/bubble/menu_tiles.dart';
import 'package:barechat/barechat/ui/widgets/bubble/reactions.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

extension BubbleMenuSheet on BCMessageBubbleInputs {
  void showActionSheet(BuildContext context) {
    // Deferred-loading-safe lookup, same reasoning as build()'s own
    // comment: this file's tests deliberately omit
    // `L10n.localizationsDelegates` from most of their MaterialApp harnesses
    // (see bubbleOf's own comment) to avoid stalling every bare-`pump()`
    // test behind an unresolved async delegate load, so `L10n.of(context)`
    // (force-unwrap) would throw here in the common case, not just on a
    // literal first frame.
    final l10n = Localizations.of<L10n>(context, L10n);
    if (event.status == BCEventStatus.error && onRetry != null) {
      // REQ-MISC-004 (FC #756): this used to be "Retry send" only, with an
      // early `return` that never reached the regular Delete tile further
      // down in this same method — on mobile (long-press is the only path
      // here; onTap also routes error events straight to onRetry, see the
      // GestureDetector above) that left no way at all to delete a failed
      // message, only retry it. A failed-send event is always outgoing
      // (it's this device's own unsent message), so Delete belongs here
      // unconditionally, same as the desktop right-click menu already does
      // for `outgoing` events (see showContextMenuAt below).
      showModalBottomSheet(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const BCIcon(BCIcons.refresh),
                title: Text(l10n?.chatViewRetrySendAction ?? 'Retry send'),
                onTap: () {
                  Navigator.pop(ctx);
                  onRetry?.call();
                },
              ),
              Tooltip(
                message:
                    l10n?.chatViewDeleteMessageTooltip ??
                    'Delete this message — this cannot be undone',
                child: ListTile(
                  leading: const BCIcon(BCIcons.trash),
                  title: Text(l10n?.delete ?? 'Delete'),
                  onTap: () {
                    Navigator.pop(ctx);
                    onDelete();
                  },
                ),
              ),
            ],
          ),
        ),
      );
      return;
    }
    final displayText =
        event.formattedBody != null && event.formattedBody!.isNotEmpty
        ? stripHtml(event.formattedBody!)
        : (event.body ?? '');
    final formattedBody = event.formattedBody ?? '';
    final hasCodeBlock =
        displayText.contains('```') ||
        formattedBody.contains('<code>') ||
        formattedBody.contains('<pre>');
    final locationLabel =
        event.content?['org.matrix.msc3488.location']?['label']?.toString() ??
        event.content?['label']?.toString() ??
        '';
    // REQ-CHAT-046/REQ-MISC-006: the geo URI this menu's location actions
    // (Copy geo URI/coordinates/location URL, "Open in Maps") operate on —
    // a top-level `geo_uri` for the pre-existing `m.location` msgtype, or
    // ruma's nested `org.matrix.msc3488.location.uri` for an `m.beacon`
    // position update (see the beacon-rendering comment above for why
    // that's a different field name, not just a different path).
    final menuGeoUri = event.messageType == 'm.location'
        ? (event.content?['geo_uri']?.toString() ?? '')
        : (event.content?['org.matrix.msc3488.location']?['uri']?.toString() ??
              '');
    final mimeType = fileMimeType(event);
    showModalBottomSheet(
      context: context,
      // The action list is long and grows as more message types add
      // actions, so the default 9/16-of-the-screen cap clipped it: the
      // items past the cap were unreachable rather than merely scrolled.
      // Measured at 1372px over on a default test surface, and this sheet
      // only got longer. Scrollable now, with the cap kept as a bound so
      // the sheet still fills a short screen top to bottom when it must.
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.9,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ...menuHeader(context, ctx: ctx, l10n: l10n),
                ...replyTiles(context, ctx: ctx, l10n: l10n),
                ...copyTiles(context, ctx: ctx, l10n: l10n, displayText: displayText, hasCodeBlock: hasCodeBlock),
                ...mediaTiles(context, ctx: ctx, l10n: l10n, locationLabel: locationLabel, menuGeoUri: menuGeoUri),
                ...senderTiles(context, ctx: ctx, l10n: l10n),
                ...fileTiles(context, ctx: ctx, l10n: l10n, mimeType: mimeType),
                ...ownTiles(ctx: ctx, l10n: l10n),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Message type and time, the selection hint, quick reactions.
  List<Widget> menuHeader(BuildContext context, {required BuildContext ctx, required L10n? l10n}) => [
      Padding(
        padding: const EdgeInsets.fromLTRB(BCTokens.space16, BCTokens.space10, BCTokens.space16, 0),
        child: Tooltip(
          message:
              l10n?.chatViewMessageTypeTooltip(messageTypeLabel(ctx)) ??
              'Message type: ${messageTypeLabel(ctx)}',
          child: Text(
            '${messageTypeLabel(ctx)} · ${fullTimestamp(DateTime.fromMillisecondsSinceEpoch(event.originServerTs).toLocal(), Localizations.localeOf(ctx))}',
            style: TextStyle(
              fontSize: BCTokens.sizeMeta,
              color: Theme.of(ctx).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(BCTokens.space16, BCTokens.space2, BCTokens.space16, 0),
        child: Text(
          l10n?.chatViewLongPressElsewhereHint ??
              'Long-press elsewhere to select text',
          style: TextStyle(
            fontSize: BCTokens.sizeChip,
            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(0, BCTokens.space8, 0, BCTokens.space8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: BCTokens.space4),
              child: Text(
                l10n?.chatViewQuickReactionsLabel ??
                    'Quick reactions',
                style: TextStyle(
                  fontSize: BCTokens.sizeMeta,
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              // REQ-THEME-019: each was a bare GestureDetector —
              // reachable by mouse/touch only, invisible to keyboard
              // focus traversal. Material + InkWell is focusable and
              // Enter/Space-activatable by default.
              children:
                  quickReactions
                      .map<Widget>(
                        (emoji) => Semantics(
                          identifier: ChatIds.quickReaction,
                          button: true,
                          label:
                              l10n?.chatViewReactWithLabel(emoji) ??
                              'React with $emoji',
                          child: Material(
                            type: MaterialType.transparency,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () {
                                Navigator.pop(ctx);
                                toggleReaction(context, emoji);
                              },
                              child: ExcludeSemantics(
                                child: Text(
                                  emoji,
                                  style: const TextStyle(
                                    fontSize: 28,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      )
                      .toList()
                    ..add(
                      Tooltip(
                        message:
                            l10n?.chatViewMoreReactionsTooltip ??
                            'More reactions',
                        child: Semantics(
                          button: true,
                          label:
                              l10n?.chatViewMoreReactionsTooltip ??
                              'More reactions',
                          child: Material(
                            type: MaterialType.transparency,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () {
                                Navigator.pop(ctx);
                                showReactionPicker(context);
                              },
                              child: const ExcludeSemantics(
                                child: BCIcon(BCIcons.plus, size: 24),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: BCTokens.space6),
        child: Text(
          Localizations.of<L10n>(context, L10n)?.messageBubbleFontSizeLabel(fontSizeLabel()) ??
              'Font: ${fontSizeLabel()}',
          style: TextStyle(
            fontSize: BCTokens.sizeMeta,
            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
      const Divider(height: 1),
  ];
}
