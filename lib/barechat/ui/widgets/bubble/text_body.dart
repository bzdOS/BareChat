// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_TEXT_BODY

import 'package:barechat/barechat/ui/open_link.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/body_style.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_spans.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_widgets.dart';

extension BubbleTextBody on BCMessageBubbleInputs {
  /// An m.emote message.
  Widget emoteBody(BuildContext context, {required ThemeData theme, required L10n? l10n, required String displayBody}) =>
      codeBody(
        Tooltip(
          message:
              l10n?.chatViewEmoteMessageTooltip ??
              'Emote message (/me)',
          child: RichText(
            text: TextSpan(
              children: [
                TextSpan(
                  text:
                      '* ${shortSenderId(event.senderId ?? '')} ',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontStyle: FontStyle.italic,
                    color: outgoing
                        ? theme
                              .colorScheme
                              .onPrimary
                        : theme
                              .colorScheme
                              .onSurface,
                  ),
                ),
                ...linkifyWithEmoji(
                  displayBody,
                  bodyStyle(
                    theme,
                    displayBody,
                  ).copyWith(
                    fontStyle: FontStyle.italic,
                  ),
                  context,
                ),
              ],
            ),
          ),
        ),
      );

  /// An m.notice message.
  Widget noticeBody(BuildContext context, {required ThemeData theme, required L10n? l10n, required bool hasFormatted, required String displayBody}) =>
      Tooltip(
        message:
            l10n?.chatViewNoticeMessageTooltip ??
            'Automated notice message',
        child: hasFormatted
            ? RichText(
                text: TextSpan(
                  children: parseHtmlToStyled(
                    event.formattedBody!,
                    bodyStyle(
                      theme,
                      displayBody,
                    ).copyWith(
                      color: outgoing
                          ? null
                          : theme
                                .colorScheme
                                .onSurfaceVariant,
                    ),
                    linkOwner: context,
                    onLink: (uri) => openMessageLink(
                      context,
                      uri.toString(),
                      roomId: roomId,
                      onJumpToEvent: onJumpToEvent,
                    ),
                    imageSpan: htmlImageSpan,
                    linkColor: BCPalette.of(
                      context,
                    ).blue,
                  ),
                ),
              )
            : ExpandableText(
                storageId: event.id,
                text: displayBody,
                maxLines:
                    AppState().doubleOf(
                          SettingKeys
                              .previewLines,
                        ) ==
                        0
                    ? 8
                    : AppState()
                          .doubleOf(SettingKeys.previewLines)
                          .round(),
                textDirection:
                    isRtlText(displayBody)
                    ? TextDirection.rtl
                    : null,
                style: bodyStyle(
                  theme,
                  displayBody,
                ).copyWith(
                  color: outgoing
                      ? null
                      : theme
                            .colorScheme
                            .onSurfaceVariant,
                ),
              ),
      );

  /// A message with formatted_body.
  Widget formattedTextBody(BuildContext context, {required ThemeData theme, required L10n? l10n}) =>
      codeBody(
        Tooltip(
          message:
              l10n?.chatViewFormattedMessageTooltip ??
              'Formatted message — long-press to copy',
          child: RichText(
            text: TextSpan(
              children: parseHtmlToStyled(
                event.formattedBody!,
                richBodyStyle(theme),
                linkOwner: context,
                onLink: (uri) => openMessageLink(
                  context,
                  uri.toString(),
                  roomId: roomId,
                  onJumpToEvent: onJumpToEvent,
                ),
                imageSpan: htmlImageSpan,
              ),
            ),
          ),
        ),
      );

  /// Formatted text that holds code.
  Widget monospaceBody({required ThemeData theme, required List<TextSpan>? displaySpans}) =>
      codeBody(
        RichText(
          text: TextSpan(
            children: displaySpans,
            style: richBodyStyle(theme),
          ),
        ),
      );

  /// Text with ||spoilers||.
  Widget spoilerBody({required ThemeData theme, required String displayBody}) =>
      codeBody(
        RichText(
          text: TextSpan(
            children: revealableSpoilerSpans(
              displayBody,
              richBodyStyle(theme),
            ),
          ),
        ),
      );

  /// Text that matches the in-room search.
  Widget searchMatchBody(BuildContext context, {required ThemeData theme, required L10n? l10n, required String displayBody, required int searchMatches}) =>
      codeBody(
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment:
              CrossAxisAlignment.start,
          children: [
            Flexible(
              child: Tooltip(
                message:
                    l10n?.chatViewSearchMatchTooltip ??
                    'Search match',
                child: RichText(
                  text: TextSpan(
                    children: highlightSpans(
                      displayBody,
                      searchHighlight!,
                      bodyStyle(
                        theme,
                        displayBody,
                      ),
                      BCPalette.of(context),
                      theme.brightness,
                    ),
                  ),
                ),
              ),
            ),
            if (searchMatches > 1)
              Padding(
                // REQ-L10N-002: direction-aware — separates
                // this tag from the matched text that
                // precedes it in reading order.
                padding:
                    const EdgeInsetsDirectional.only(
                      start: BCTokens.space6,
                    ),
                child: Text(
                  (maybeL10n(context)?.messageSearchMatches(searchMatches) ?? '$searchMatches matches'),
                  style: TextStyle(
                    fontSize: BCTokens.sizeChip,
                    color: outgoing
                        ? theme
                              .colorScheme
                              .onPrimary
                              .withValues(
                                alpha: 0.7,
                              )
                        : theme
                              .colorScheme
                              .onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      );

  /// Text with links, mentions or custom emoji.
  Widget linkedBody(BuildContext context, {required ThemeData theme, required String displayBody}) =>
      codeBody(
        RichText(
          text: TextSpan(
            children: linkifyWithEmoji(
              displayBody,
              bodyStyle(theme, displayBody),
              context,
            ),
          ),
        ),
      );

  /// Plain text.
  Widget plainBody({required ThemeData theme, required L10n? l10n, required String displayBody, required bool onlyEmoji}) =>
      codeBody(
        bodyStatsHint(
          l10n,
          emojiOnlyTooltip(
            onlyEmoji,
            l10n,
            onlyEmoji
                // FC: emoji-only bodies are plain text, so render
                // them selectable (with the large sticker-like font
                // and tooltip kept intact).
                ? SelectableText(
                    displayBody,
                    textDirection:
                        isRtlText(displayBody)
                        ? TextDirection.rtl
                        : null, // FC #63/#3302
                    style: bodyStyle(
                      theme,
                      displayBody,
                    ),
                  )
                : Semantics(
                    // Screen-reader hint only: no hover
                    // Tooltip over the body text (it
                    // covered the bubble under a resting
                    // mouse). The copy itself is the
                    // "Copy reply" menu action.
                    hint:
                        l10n?.chatViewCopyPlainTextTooltip ??
                        'Copy plain text',
                    child: ExpandableText(
                      storageId: event.id,
                      text: displayBody,
                      maxLines:
                          AppState().doubleOf(
                                SettingKeys.previewLines,
                              ) ==
                              0
                          ? 8
                          : AppState()
                                .doubleOf(
                                  SettingKeys.previewLines,
                                )
                                .round(),
                      textDirection:
                          isRtlText(displayBody)
                          ? TextDirection.rtl
                          : null, // FC #63/#3302
                      style: bodyStyle(
                        theme,
                        displayBody,
                      ),
                    ),
                  ),
          ),
        ),
      );
}
