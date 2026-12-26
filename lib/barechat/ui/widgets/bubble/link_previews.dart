// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_LINK_PREVIEWS

import 'package:barechat/barechat/ui/open_link.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds, ChatKeys;
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/link_cards.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_spans.dart';

extension BubbleLinkPreviews on BCMessageBubbleInputs {
  /// Preview cards, or the collapsed row when previews are off.
  List<Widget> linkPreviewSection({required ThemeData theme, required L10n? l10n, required bool linkPreviewsOn, required List<({String url, OGData? og})> previewPairs, required String? previewUrl, required OGData? ogData}) => [
      // Previews on: REQ-CHAT-056 — one card per link that has OG data so
      // far, so a message with several links no longer collapses to at
      // most one preview overall.
      //
      // The two cases below used to be one `if (linkPreviewsOn) … else …`
      // wrapping the `for`, which read as intended but did not parse that
      // way: Dart binds a dangling `else` to the nearest `if`, so the
      // `else` attached to `if (pair.og != null)` inside the loop instead.
      // The collapsed hint was therefore unreachable in the very case it
      // exists for (previews off) and could only appear with previews ON,
      // for a link still missing OG data — and even then only when some
      // other link in the same message already had data, since the outer
      // guard required `previewPairs.any((p) => p.og != null)`. Splitting
      // them into two independent, fully-guarded elements says what was
      // meant and cannot rebind.
      if (!isImage && linkPreviewsOn)
        for (final pair in previewPairs)
          if (pair.og != null)
            withContainerSemanticsId(ChatIds.urlPreviewStack, Stack(
              key: ChatKeys.urlPreviewStack(pair.url),
              children: [
                BCUrlPreview(
                  data: pair.og!,
                  resolvedImage: pair.og!.image != null
                      ? resolveMxc(pair.og!.image!)
                      : null,
                ),
                Positioned(
                  top: 9,
                  right: 40,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 110),
                    child: Text(
                      l10n?.chatViewSwipeToHideHint ?? 'Swipe to hide',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: BCTokens.sizeChip,
                        color: theme.colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.7),
                      ),
                    ),
                  ),
                ),
              ],
            )),
      // Previews off: one muted "Show preview · domain" row for the first
      // link, which reveals that single link on demand.
      if (!isImage && !linkPreviewsOn && previewUrl != null)
        CollapsedLinkHint(
          url: previewUrl,
          domain: hostOf(previewUrl),
          ogData: ogData,
          resolvedImage: ogData?.image != null
              ? resolveMxc(ogData!.image!)
              : null,
          outgoing: outgoing,
          open: (context, url) => openMessageLink(
            context,
            url,
            roomId: roomId,
            onJumpToEvent: onJumpToEvent,
          ),
        ),
  ];
}
