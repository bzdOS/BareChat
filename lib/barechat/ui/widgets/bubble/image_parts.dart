// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_IMAGE_PARTS

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/image_content.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';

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
        Icon(Icons.broken_image, size: 16, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            l10n?.chatViewImageNoSource ?? 'Image unavailable',
            style: TextStyle(fontSize: 13, color: color),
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
  Widget stickerSemantics(L10n? l10n, Widget child) {
    if (event.messageType != 'm.sticker') return child;
    return Semantics(
      label: [l10n?.stickerLabel ?? 'Sticker', ?stickerNameOf()].join(' '),
      child: child,
    );
  }

  /// Wrap [child] in a filename [Tooltip] when [body] is non-empty.
  Widget fileTooltip(String? body, Widget child) {
    if (body == null || body.isEmpty) return child;
    return Tooltip(message: body, child: child);
  }

  /// Small muted chip labeling a sticker message, rendered below the sticker
  /// image. Mirrors the 'edited' chip style in the bubble footer.
  Widget stickerCaption(ThemeData theme, BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final stickerName = stickerNameOf();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        BCHoverTip(
          semanticsTooltip: true,
          message: l10n?.chatViewStickerMessageTooltip ?? 'Sticker message',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              l10n?.stickerLabel ?? 'Sticker',
              style: TextStyle(
                fontSize: 10,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        if (stickerName != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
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
                          fontSize: 11,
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
  String? stickerNameOf() {
    final body = event.body;
    if (body == null || body.isEmpty) return null;
    if (body.startsWith('mxc://') ||
        body.startsWith('http://') ||
        body.startsWith('https://')) {
      return null;
    }
    return body;
  }
}
