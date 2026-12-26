// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_BODY

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/audio_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/facts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/file_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/image_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/location_content.dart';
import 'package:barechat/barechat/ui/widgets/bubble/pending_media.dart';
import 'package:barechat/barechat/ui/widgets/bubble/poll_body.dart';
import 'package:barechat/barechat/ui/widgets/bubble/reply_quote.dart';
import 'package:barechat/barechat/ui/widgets/bubble/sender.dart';
import 'package:barechat/barechat/ui/widgets/bubble/system_bodies.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_body.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_spans.dart';
import 'package:barechat/barechat/ui/widgets/bubble/video_parts.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

extension BubbleBody on BCMessageBubbleInputs {
  /// Forwarded tag, quote and the body of the kind this event is.
  List<Widget> messageBody(BuildContext context, {required ThemeData theme, required L10n? l10n, required bool hasFormatted, required String displayBody, required List<TextSpan>? displaySpans, required int searchMatches, required bool onlyEmoji, required bool hasSpoilers, required String fileMeta, required String fileExt, required String mimeType, required String fileSizeText, required Color fileIconColor, required bool isMediaFile, required Widget? imageContent, required Widget? videoContent}) => [
      if (isForwarded)
        Padding(
          padding: const EdgeInsets.only(bottom: BCTokens.space4),
          child: Tooltip(
            message:
                l10n?.chatViewForwardedTooltip ??
                'This message was forwarded',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BCIcon(
                  BCIcons.forward,
                  size: BCTokens.sizeMeta,
                  color: forwardedTagColor(theme),
                ),
                const SizedBox(width: 3),
                Text(
                  l10n?.chatViewForwardedLabel ??
                      'Forwarded',
                  style: TextStyle(
                    fontSize: BCTokens.sizeMeta,
                    color: forwardedTagColor(theme),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (!isRedacted &&
          event.threadRoot != null &&
          lookupEvent != null)
        ...replyQuote(theme, context),
      if (isRedacted)
        redactedBody(theme, l10n)
      else if (isDecryptFailure)
        decryptFailureBody(theme, context)
      else if (isUnsupported)
        unsupportedBody(theme, context)
      // An encrypted room's attachment carries its URL inside
      // content.file, not content.url -- the shape our own client
      // sends (see BareChatBackend.uploadMediaForRoom). The gate
      // used to test only imageUrl, so every image in an encrypted
      // room missed this branch and fell through to the text one
      // below, printing the filename. This now matches the
      // condition imageContent is already built with a few lines up,
      // and the leaf it hands to (BCMediaImage) already takes either
      // source and decrypts the encrypted one.
      else if (isImage &&
          (imageUrl != null || imageFile != null || isPendingMedia(event)))
        // FC #2029: readable text under dark images, FC #2754: constrain caption
        // Long-press image to save
        imageBody(context, theme: theme, l10n: l10n, imageContent: imageContent)
      // An event that says it is an image but carries no source at
      // all -- neither content.url nor content.file -- used to fall
      // through to the text branch below, which printed event.body.
      // For an image that body is the FILENAME, so the row read as
      // a message whose text happened to be "photo.png": the type was
      // recognised and the picture simply was not drawn, with nothing
      // on screen saying why. The filename is deliberately NOT shown
      // here -- printing it is the defect, and a name without a source
      // identifies nothing the user can act on.
      else if (isImage &&
          imageUrl == null &&
          imageFile == null)
        imageWithoutSourceBody(theme, context)
      else if (event.messageType == 'm.file')
        fileBody(context, theme: theme, l10n: l10n, fileMeta: fileMeta, fileExt: fileExt, mimeType: mimeType, fileSizeText: fileSizeText, fileIconColor: fileIconColor, isMediaFile: isMediaFile)
      else if (event.messageType == 'm.audio')
        audioBody(context, theme: theme, l10n: l10n, fileMeta: fileMeta, fileSizeText: fileSizeText)
      else if (event.messageType == 'm.video')
        videoBody(theme: theme, fileMeta: fileMeta, videoContent: videoContent)
      else if (event.messageType == 'm.location')
        locationBody(context)
      // REQ-CHAT-011: `m.emote` renders as "* Alice waves" in
      // italics — the sender name is added purely for display
      // (never stored in the body), so re-editing the message
      // never feeds a literal leading "*" back through markdown
      // parsing. Checked ahead of the generic hasFormatted/
      // displaySpans/else branches below so an emote with a
      // formatted_body (e.g. from markdown) still gets emote
      // styling instead of plain formatted-message rendering.
      else if (event.messageType == 'm.emote')
        emoteBody(context, theme: theme, l10n: l10n, displayBody: displayBody)
      // REQ-CHAT-011: `m.notice` (bot/automated messages) is
      // visually distinguished from a normal message with a
      // tinted background, accent border and bot icon, rather
      // than falling into the "Unsupported message type"
      // placeholder or rendering identically to plain text.
      else if (event.messageType == 'm.notice')
        noticeBody(context, theme: theme, l10n: l10n, hasFormatted: hasFormatted, displayBody: displayBody)
      else if (event.body != null &&
          event.body!.isNotEmpty &&
          isImage)
        Text(
          event.body!,
          style: TextStyle(
            fontSize: BCTokens.sizeBody,
            color: outgoing
                ? theme.colorScheme.onPrimary
                : theme.colorScheme.onSurface,
          ),
        )
      else if (hasFormatted)
        formattedTextBody(context, theme: theme, l10n: l10n)
      else if (displaySpans != null &&
          displaySpans.any(
            (s) => s.style?.fontFamily == BCTokens.fontMono,
          ))
        monospaceBody(theme: theme, displaySpans: displaySpans)
      // REQ-CHAT-046/REQ-MISC-006: the `m.beacon_info`
      // announcement itself — renders "live"/"ended" computed
      // straight from THIS event's own `live`/`ts`/`timeout`
      // fields (MSC3489's own liveness formula: `live && ts +
      // timeout > now`, mirroring ruma's `BeaconInfoEventContent
      // ::is_live()`), not a static pin. This is what makes a
      // recipient's timeline visibly distinguish an active
      // share from the one-shot `m.location` pin, without
      // needing an in-app map.
      else if (beaconInfoEventTypes.contains(
        event.eventType,
      ))
        beaconInfoBody()
      // REQ-CHAT-046/REQ-MISC-006: one `m.beacon` position
      // update — same OSM-backed rendering as the one-shot
      // `m.location` pin ([_LocationContent]), plus a "LIVE"
      // tag so it doesn't read as just another static pin.
      else if (beaconEventTypes.contains(
        event.eventType,
      ))
        beaconBody(context, theme: theme, l10n: l10n)
      else if (event.eventType == 'm.poll.start')
        pollBody(context, theme: theme)
      else if (hasSpoilers)
        spoilerBody(theme: theme, displayBody: displayBody)
      else if (searchHighlight != null &&
          searchHighlight!.isNotEmpty &&
          displayBody.toLowerCase().contains(
            searchHighlight!.toLowerCase(),
          ))
        searchMatchBody(context, theme: theme, l10n: l10n, displayBody: displayBody, searchMatches: searchMatches)
      // REQ-EMOJI-006/REQ-EMOJI-019: the `hasCustomEmojiMatch`
      // half of this gate is what actually routes a message
      // containing only a `:shortcode:` custom emoji (no
      // URL/mention otherwise) into the spans-based renderer
      // at all — previously such a body fell straight to the
      // plain-text `else` below, so a `:shortcode:` never had
      // anywhere in the render tree to become anything but
      // literal text, no matter what a room's pack contained.
      else if (linkRegExp.hasMatch(displayBody) ||
          hasCustomEmojiMatch(
            displayBody,
            customEmoji,
          ))
        linkedBody(context, theme: theme, displayBody: displayBody)
      else
        plainBody(theme: theme, l10n: l10n, displayBody: displayBody, onlyEmoji: onlyEmoji),
  ];
}
