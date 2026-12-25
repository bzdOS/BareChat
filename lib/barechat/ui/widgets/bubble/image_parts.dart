// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_IMAGE_PARTS

import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:barechat/barechat/features/outgoing_preview.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/image_content.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/pending_media.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Best-effort count of image attachments on this message.
///
/// Matrix has no multi-image standard, so a gallery only appears when a
/// client attaches a list under `content['images']`. Otherwise we fall back
/// to counting the primary `url` and any `info.thumbnail_url` as separate
/// attachment slots, mirroring how [ImageContent] renders them.
int imageCountOf(BCEvent event) {
  final content = event.content;
  final images = content?['images'];
  if (images is List && images.isNotEmpty) return images.length;
  var count = 0;
  if (content?['url'] != null) count++;
  final info = content?['info'];
  if (info is Map && info['thumbnail_url'] != null) count++;
  return count;
}

extension BubbleImageParts on BCMessageBubbleInputs {
  /// Muted placeholder for unsupported message types: a help icon and short
  /// text, with the raw event still reachable via 'View source'.
  /// Placeholder for an image event with no source at all. Shaped like the
  /// failed-to-load placeholder in image_preview.dart on purpose: a broken-image
  /// icon over one muted line, and no extra Semantics wrapper -- the visible Text
  /// is what names the row, exactly as it does there.
  ///
  /// It carries no filename. The filename is event.body for an image, and
  /// rendering it as message text is the defect this branch replaces -- so putting
  /// it back inside the placeholder would restore the same confusion wearing a
  /// different shape.
  Widget imageWithoutSourceBody(ThemeData theme, BuildContext context) {
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    // Deferred-loading-safe lookup -- this runs from build() on the first frame,
    // before the locale delegate has resolved (see unsupportedBody for why).
    final l10n = Localizations.of<L10n>(context, L10n);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        BCIcon(BCIcons.imageOff, size: 16, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            l10n?.chatViewImageNoSource ?? 'Image unavailable',
            style: TextStyle(fontSize: BCTokens.sizeBody, color: color),
          ),
        ),
      ],
    );
  }

  /// Alt text for the image tooltip: the body when it is a real caption
  /// rather than a content/fetch URL, or null otherwise.
  String? imageAltText() {
    final body = event.body;
    if (body == null || body.isEmpty || isUrl(body)) return null;
    return body;
  }

  /// Semantics label for a sticker's image node: the localized 'Sticker'
  /// word plus the sticker's name, so a screen reader can tell which sticker
  /// it is. Only semantics change; nothing drawn differs. Other message
  /// types pass through untouched.
  Widget _stickerSemantics(L10n? l10n, Widget child) {
    if (event.messageType != 'm.sticker') return child;
    return Semantics(
      label: [l10n?.stickerLabel ?? 'Sticker', ?_stickerName()].join(' '),
      child: child,
    );
  }

  /// Wrap [child] in a filename [Tooltip] when [body] is non-empty.
  Widget _fileTooltip(String? body, Widget child) {
    if (body == null || body.isEmpty) return child;
    return Tooltip(message: body, child: child);
  }

  /// Small muted chip labeling a sticker message, rendered below the sticker
  /// image. Mirrors the 'edited' chip style in the bubble footer.
  Widget _stickerCaption(ThemeData theme, BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final stickerName = _stickerName();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        BCHoverTip(
          semanticsTooltip: true,
          message: l10n?.chatViewStickerMessageTooltip ?? 'Sticker message',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: BCTokens.space6, vertical: 1),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              l10n?.stickerLabel ?? 'Sticker',
              style: TextStyle(
                fontSize: BCTokens.sizeChip,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        if (stickerName != null)
          Padding(
            padding: const EdgeInsets.only(top: BCTokens.space2),
            child: Tooltip(
              // FC: the sticker name is a hover target that copies the name to
              // the clipboard on tap — same gesture as the audio-filename
              // caption, so the hint says so and never misleads.
              message:
                  l10n?.chatViewStickerNameTapToCopyTooltip ??
                  'Sticker name — tap to copy',
              // REQ-THEME-019: was a bare GestureDetector — see the
              // timestamp fix above for the full rationale.
              child: Semantics(
                button: true,
                label:
                    l10n?.chatViewCopyStickerNameLabel(stickerName) ??
                    'Copy sticker name: $stickerName',
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: stickerName));
                      ScaffoldMessenger.of(context)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(
                          SnackBar(
                            content: Text(
                              l10n?.chatViewStickerNameCopiedMessage ??
                                  'Sticker name copied',
                            ),
                            duration: Duration(seconds: 2),
                          ),
                        );
                    },
                    child: ExcludeSemantics(
                      child: Text(
                        stickerName,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: BCTokens.sizeMeta,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// The sticker name to show under the 'Sticker' chip, or null when the body
  /// is empty or just a default — i.e. the sticker's own content URL.
  String? _stickerName() {
    final body = event.body;
    if (body == null || body.isEmpty) return null;
    if (body.startsWith('mxc://') ||
        body.startsWith('http://') ||
        body.startsWith('https://')) {
      return null;
    }
    return body;
  }

  /// An image or sticker that has a source.
  Widget imageBody(BuildContext context, {required ThemeData theme, required L10n? l10n, required Widget? imageContent}) =>
      event.messageType == 'm.sticker'
          ? Column(
              crossAxisAlignment:
                  CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                BCHoverTip(
                  semanticsTooltip: true,
                  message:
                      l10n?.chatViewStickerTapToViewTooltip ??
                      'Sticker — tap to view',
                  child: imageContent!,
                ),
                const SizedBox(height: 2),
                _stickerCaption(theme, context),
              ],
            )
          : imageContent!;

  /// The picture widget, or null when this is not an image with a source.
  Widget? imageContentFor(BuildContext context, {required L10n? l10n, required String displayBody, required String mimeType, required int imageCount}) =>
      isImage && (imageUrl != null || imageFile != null || isPendingMedia(event))
          ? _stickerSemantics(
              l10n,
              _fileTooltip(
              event.messageType == 'm.sticker' ? _stickerName() : imageAltText(),
              ImageContent(
                pending: isPendingMedia(event)
                    ? PendingPicture(
                        event: event,
                        fallback: PendingName(
                          event: event,
                          color: outgoing
                              ? Theme.of(context).colorScheme.onPrimary
                              : Theme.of(context).colorScheme.onSurface,
                        ),
                      )
                    : null,
                placeholder: OutgoingPreview.of(event),
                onShown: () => OutgoingPreview.release(event),
                maxWidth: event.messageType == 'm.sticker'
                    ? stickerMaxExtent
                    : null,
                imageUrl: imageUrl,
                imageFile: imageFile,
                jobId: event.id,
                eventId: event.id,
                autoLoad: autoLoadImage,
                displayBody: displayBody,
                fileName: sentFileName(
                  event.content,
                  event.body,
                  msgtype: event.messageType,
                ),
                mimeType: mimeType,
                // REQ-MEDIA-044: this is the actual on-screen caption row
                // under the image — gated by 'showCaptions' (the tooltip a
                // few lines above is hover/long-press accessibility text, not
                // a displayed caption, so it isn't gated the same way).
                alt: event.messageType == 'm.sticker' || !showCaptions
                    ? null
                    : imageAltText(),
                imageCount: imageCount,
                size: event.content?['info']?['size'] is num
                    ? event.content?['info']?['size'] as num
                    : null,
                info: event.content?['info'],
                onFullscreen: () => context.push(
                  '/bc/image',
                  extra: {
                    'url': imageUrl,
                    'file': imageFile,
                    'hero': 'img-${event.id}',
                    'filename': sentFileName(
                      event.content,
                      event.body,
                      msgtype: event.messageType,
                    ),
                  },
                ),
                // REQ-CHAT-026: no `hero` tag — the double-tap-to-zoom entry
                // opens already zoomed in, and animating a Hero transition
                // into a view that's simultaneously animating its own zoom
                // reads as janky; the plain fade/slide MaterialPage
                // transition is enough for this less-common entry point.
                onDoubleTapZoom: () => context.push(
                  '/bc/image',
                  extra: {
                    'url': imageUrl,
                    'file': imageFile,
                    'filename': sentFileName(
                      event.content,
                      event.body,
                      msgtype: event.messageType,
                    ),
                    'zoom': true,
                  },
                ),
              ),
            ),
            )
          : null;
}
