// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_REPLY_QUOTE

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/audio_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/body_style.dart';
import 'package:barechat/barechat/ui/widgets/bubble/file_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/sender.dart';
import 'package:barechat/barechat/ui/widgets/bubble/video_parts.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Filename shown under the sender name when a file/video/audio original is
/// quoted: the original's body when it is a real name, or empty (icon-only
/// quote) when the body is missing or just a content/fetch URL.
String _quoteMediaFilename(BCEvent original) {
  final name = original.body ?? '';
  if (name.isNotEmpty && !isUrl(name)) return name;
  return '';
}

extension BubbleReplyQuote on BCMessageBubbleInputs {
  /// A quoted preview of the message this event replies to (FC #2378).
  List<Widget> replyQuote(ThemeData theme, BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final original = lookupEvent?.call(event.threadRoot!);
    if (original == null) {
      // FC #3389: the quoted event isn't in the loaded timeline, so show a
      // subtle placeholder instead of an empty preview.
      final textColor = outgoing
          ? theme.colorScheme.onPrimary
          : theme.colorScheme.onSurface;
      return [
        Tooltip(
          message:
              l10n?.chatViewTapToJumpIfLoadedTooltip ?? 'Tap to jump if loaded',
          // REQ-CHAT-016: this used to be a dead end — the tooltip/label
          // promised "tap to load" but no tap handler existed at all. Wire
          // it to the same jump-to-original path the loaded case below
          // uses, so it's at least consistent (jumping succeeds once the
          // original scrolls into the already-loaded window; paging further
          // back to fetch a not-yet-loaded original is a separate, tracked
          // gap — see REQ-CHAT-039).
          child: InkWell(
            onTap: onReplyTap == null
                ? null
                : () => onReplyTap!(event.threadRoot!),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(BCTokens.radiusChip),
              child: Container(
                // REQ-L10N-002: deliberately left physical, unlike the
                // header/footer spacing fixed elsewhere in this file this
                // pass — this blockquote-style accent bar is a `Border`
                // (`BoxDecoration.border`), which doesn't mirror under
                // Directionality the way `EdgeInsetsDirectional` does, so
                // converting just this padding to `start`/`end` without also
                // switching the border itself to `BorderDirectional` would
                // strand the padding on the opposite side from the bar it's
                // meant to clear — a net regression, not a fix. Left as a
                // matched physical pair rather than a half-converted one;
                // out of this requirement's specific verify scope (the
                // per-message header/footer row), so not attempted this pass.
                padding: const EdgeInsets.fromLTRB(BCTokens.space8, BCTokens.space4, BCTokens.space8, BCTokens.space4),
                decoration: BoxDecoration(
                  color: outgoing
                      ? theme.colorScheme.primary.withValues(alpha: 0.08)
                      : BCPalette.of(context).sur2,
                  border: Border(
                    left: BorderSide(
                      color: theme.colorScheme.primary,
                      width: 3,
                    ),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        l10n?.chatViewOriginalMessageNotLoadedLabel ??
                            'Original message not loaded',
                        style: TextStyle(
                          fontSize: BCTokens.sizeBodySmall,
                          fontStyle: FontStyle.italic,
                          color: textColor.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      l10n?.chatViewTapToLoadLabel ?? 'Tap to load',
                      style: TextStyle(
                        fontSize: BCTokens.sizeMeta,
                        color: textColor.withValues(alpha: 0.45),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
      ];
    }
    final isMediaOriginal =
        original.messageType == 'm.file' ||
        original.messageType == 'm.video' ||
        original.messageType == 'm.audio';
    // REQ-CHAT-016/FC #276: a reply to a story used to fall into the plain
    // text branch below and show only its bare body (or nothing) — no hint
    // of what the original story actually was. Treat it like m.image for
    // thumbnail purposes (a story is a photo/video post with the same
    // `content.url`/`content.file` shape) so the quote shows real content.
    final isStoryOriginal = original.messageType == 'im.barechat.story';
    final body = original.redacted
        ? (l10n?.chatViewMessageRemovedLabel ?? 'Message removed')
        : isMediaOriginal
        ? _quoteMediaFilename(original)
        : isStoryOriginal
        ? (original.body != null && original.body!.isNotEmpty
              ? original.body!
              : (l10n?.composerStoryFallbackCaption ?? 'Story'))
        : original.formattedBody != null && original.formattedBody!.isNotEmpty
        ? stripHtml(original.formattedBody!)
        : (original.body ?? '');
    final quoteImageUrl =
        (original.messageType == 'm.image' || isStoryOriginal) &&
            original.content?['url'] != null
        ? resolveMxc(original.content?['url']?.toString() ?? '')
        : '';
    final quoteImageFile =
        (original.messageType == 'm.image' || isStoryOriginal) &&
            original.content?['file'] is Map
        ? Map<String, dynamic>.from(original.content!['file'] as Map)
        : null;
    var sender = displayNameFor(
      original.senderId,
      AppState().nicknames,
      memberNames,
    );
    if (outgoing &&
        original.senderId != null &&
        original.senderId == event.senderId) {
      sender = '$sender (you)';
    }
    final textColor = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface;
    // Non-image media (file/video/audio) quoted in a reply get a small
    // type-colored icon in place of the image thumbnail.
    final quoteMediaIcon = switch (original.messageType) {
      'm.file' => BCIcons.file,
      'm.video' => BCIcons.video,
      'm.audio' => BCIcons.music,
      _ => null,
    };
    // Color the quote-media icon by MIME/filename via [fileTypeColor],
    // falling back to the type (video → blue, audio → purple), then muted.
    final quoteMediaColor =
        fileTypeColor(
          original.content?['info']?['mimetype']?.toString() ?? '',
          original.body ?? '',
          BCPalette.of(context),
        ) ??
        switch (original.messageType) {
          'm.video' => BCPalette.of(context).blue,
          'm.audio' => BCPalette.of(context).violet,
          _ => null,
        } ??
        textColor.withValues(alpha: 0.6);
    // Audio/video quote originals get their duration appended to the media
    // icon row, e.g. 'Voice · 12s'.
    final quoteDuration = switch (original.messageType) {
      'm.audio' => audioDurationSeconds(original),
      'm.video' => videoDurationSeconds(original),
      _ => null,
    };
    final quoteDurationLabel = quoteDuration != null
        ? (l10n?.messageQuoteMediaDuration(
                original.messageType == 'm.audio'
                    ? l10n.messageQuoteVoiceLabel
                    : l10n.chatViewTypeVideo,
                quoteDuration,
              ) ??
              '${original.messageType == 'm.audio' ? 'Voice' : 'Video'} · ${quoteDuration}s')
        : null;
    // Plain media-type label ('File'/'Video'/'Voice') for quoted media that
    // carries no duration — the duration label above already names the type.
    final quoteMediaLabel = switch (original.messageType) {
      'm.file' => l10n?.chatViewTypeFile ?? 'File',
      'm.video' => l10n?.chatViewTypeVideo ?? 'Video',
      'm.audio' => l10n?.messageQuoteVoiceLabel ?? 'Voice',
      _ => null,
    };
    return [
      Tooltip(
        message:
            l10n?.chatViewTapToJumpTooltip ??
            'Tap to jump to the original message',
        child: InkWell(
          onTap: onReplyTap == null
              ? null
              : () => onReplyTap!(event.threadRoot!),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(BCTokens.radiusChip),
            child: Container(
              // REQ-L10N-002: deliberately left physical — same reasoning as
              // the placeholder reply-quote block above (matched physical
              // Border+padding pair; converting one without the other would
              // regress rather than fix).
              padding: const EdgeInsets.fromLTRB(BCTokens.space8, BCTokens.space4, BCTokens.space8, BCTokens.space4),
              decoration: BoxDecoration(
                color: outgoing
                    ? theme.colorScheme.primary.withValues(alpha: 0.08)
                    : BCPalette.of(context).sur2,
                border: Border(
                  left: BorderSide(
                    color: theme.colorScheme.primary,
                    width: 3,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Sender and time share a line while they fit; in a narrow
                  // bubble the time takes a line of its own, both at full size.
                  Wrap(
                    spacing: 5,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Tooltip(
                            message:
                                l10n?.chatViewReplyTapToJumpTooltip ??
                                'This message is a reply — tap to jump',
                            child: Text(
                              '↪',
                              style: TextStyle(
                                fontSize: BCTokens.sizeBodySmall,
                                color: outgoing
                                    ? theme.colorScheme.onPrimary
                                    : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Tooltip(
                            message: shortSenderId(original.senderId ?? ''),
                            child: Container(
                              padding: const EdgeInsets.all(1),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: senderColor(original.senderId, BCPalette.of(context)),
                                  width: 2,
                                ),
                              ),
                              child: BCAvatar(
                                radius: 8,
                                name: avatarInitialName(original.senderName, original.senderId),
                                resolveMxc: resolveMxc,
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                          // REQ-THEME-019: NOT converted this pass — same
                          // onLongPress-only shape as the header sender-name copy
                          // above, and the same reasoning applies: InkWell's
                          // keyboard Enter/Space activation only ever invokes
                          // `onTap` (see Flutter's InkResponse.simulateTap), never
                          // `onLongPress`, so wrapping this in InkWell as-is would
                          // make it Tab-focusable but silently do nothing on
                          // Enter/Space — a discoverable dead end, arguably worse
                          // than today's status quo. Wiring `onTap` to the same
                          // copy action to fix that would mean a plain tap on this
                          // reply-quote sender name — inside the swipe-to-reply/
                          // tap-to-select gesture region — no longer falls through
                          // to the ancestor's tap handling, a real behavior change
                          // this pass isn't confident enough to make without
                          // deeper testing. See REQ-THEME-019.
                          Flexible(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 160),
                              child: Tooltip(
                                message: original.senderId ?? '',
                                child: GestureDetector(
                                  onLongPress: () {
                                    bcHapticFeedback(); // REQ-PLAT-020
                                    Clipboard.setData(
                                      ClipboardData(text: original.senderId ?? ''),
                                    );
                                    ScaffoldMessenger.of(context)
                                      ..hideCurrentSnackBar()
                                      ..showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            l10n?.chatViewSenderIdCopiedMessage ??
                                                'Sender ID copied',
                                          ),
                                          duration: Duration(seconds: 2),
                                        ),
                                      );
                                  },
                                  child: Text(
                                    sender,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: BCTokens.sizeMeta,
                                      fontWeight: FontWeight.w700,
                                      color: outgoing
                                          ? theme.colorScheme.primary
                                          : senderColor(original.senderId, BCPalette.of(context)),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      Tooltip(
                        message:
                            l10n?.chatViewOriginalTimeTooltip ?? 'Original time',
                        child: Text(
                          fullTimestamp(
                            DateTime.fromMillisecondsSinceEpoch(
                              original.originServerTs,
                            ).toLocal(),
                            Localizations.localeOf(context),
                          ),
                          style: TextStyle(
                            fontSize: BCTokens.sizeChip,
                            color: textColor.withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (quoteImageUrl.isNotEmpty || quoteImageFile != null) ...[
                        Tooltip(
                          message: l10n?.chatViewOpenImageTooltip ?? 'Open image',
                          child: InkWell(
                            onTap: () => context.push(
                              '/bc/image',
                              extra: {
                                'url': quoteImageUrl.isNotEmpty
                                    ? quoteImageUrl
                                    : null,
                                'file': quoteImageFile,
                                'hero': 'img-${original.id}',
                              },
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: BCMediaImage(
                                url: quoteImageUrl.isNotEmpty
                                    ? quoteImageUrl
                                    : null,
                                file: quoteImageFile,
                                jobId: original.id,
                                width: 24,
                                height: 24,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => Container(
                                  width: 24,
                                  height: 24,
                                  color:
                                      theme.colorScheme.surfaceContainerHighest,
                                  child: BCIcon(
                                    BCIcons.imageOff,
                                    size: 14,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (quoteMediaIcon != null) ...[
                        Tooltip(
                          message:
                              l10n?.chatViewQuotedMediaTooltip ?? 'Quoted media',
                          child: SizedBox(
                            width: 24,
                            height: 24,
                            child: BCIcon(
                              quoteMediaIcon,
                              size: 16,
                              color: quoteMediaColor,
                            ),
                          ),
                        ),
                        if (quoteDurationLabel != null) ...[
                          const SizedBox(width: 4),
                          Text(
                            quoteDurationLabel,
                            style: TextStyle(
                              fontSize: BCTokens.sizeMeta,
                              color: textColor.withValues(alpha: 0.6),
                            ),
                          ),
                        ] else if (quoteMediaLabel != null) ...[
                          const SizedBox(width: 4),
                          Text(
                            quoteMediaLabel,
                            style: TextStyle(
                              fontSize: BCTokens.sizeMeta,
                              color: textColor.withValues(alpha: 0.6),
                            ),
                          ),
                        ],
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Tooltip(
                          message:
                              l10n?.chatViewOriginalMessageTooltip ??
                              'Original message',
                          child: SelectableText(
                            body,
                            // without minLines the field keeps two lines'
                            // height under a one-line quote
                            minLines: 1,
                            maxLines: 2,
                            style: TextStyle(
                              fontSize: isOnlyEmoji(body) ? 20 : 12,
                              color: body.startsWith('http')
                                  ? textColor.withValues(alpha: 0.45)
                                  : textColor.withValues(alpha: 0.7),
                              decoration: body.startsWith('http')
                                  ? TextDecoration.underline
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 4),
    ];
  }
}
