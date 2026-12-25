// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_IMAGE_CONTENT

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/image_download.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// purpose: Image content with optional lazy-loading (#1747): when the
/// user disabled auto-load, show a placeholder that loads on tap.
class ImageContent extends StatefulWidget {
  /// Exactly one of [imageUrl]/[imageFile] is non-null — see
  /// [BCMessageBubble.imageFile]'s doc comment.
  final String? imageUrl;
  final Map<String, dynamic>? imageFile;
  final String? jobId;
  final String eventId;
  final bool autoLoad;
  final String displayBody;

  /// What the picture is saved as ([displayBody] is its caption).
  final String? fileName;
  final String? alt;
  final num? size;
  final int imageCount;
  final Map<dynamic, dynamic>? info;

  /// Upper bound of the picture's width (a sticker's size setting); null for
  /// the usual cap of what the bubble can offer.
  final double? maxWidth;

  /// REQ-CHAT-040: the sender-declared `info.mimetype` (e.g. 'image/heic'),
  /// used only to give a HEIC/HEIF decode failure a specific, honest error
  /// message instead of the generic "tap to retry" — Flutter's `Image`
  /// widget has no built-in HEIC decoder on Android/Linux, so a HEIC photo
  /// sent from an iOS device fails to decode there no matter how many times
  /// it's retried. Empty string when the event carries no mimetype.
  final String mimeType;
  final VoidCallback onFullscreen;

  /// REQ-CHAT-026 (#665/#1559/#2242): opens the same fullscreen viewer as
  /// [onFullscreen] but pre-zoomed — the thumbnail itself has no room to
  /// "zoom" in place, so a double-tap here opens straight into an animated
  /// zoom-in instead. Null when there's no fullscreen viewer to open at all
  /// (defensive default; the one real call site below always provides it
  /// alongside [onFullscreen]).
  final VoidCallback? onDoubleTapZoom;

  /// The own send's picture, shown until the server's one is on screen.
  final ImageProvider? placeholder;
  final VoidCallback? onShown;

  /// The picture of a send not yet on the server, in place of the real one:
  /// same width and caption rows, nothing to open or save.
  final Widget? pending;
  const ImageContent({super.key, 
    this.pending,
    this.placeholder,
    this.onShown,
    this.maxWidth,
    this.imageUrl,
    this.imageFile,
    this.jobId,
    required this.eventId,
    required this.autoLoad,
    required this.displayBody,
    this.fileName,
    this.alt,
    this.size,
    this.imageCount = 1,
    this.info,
    this.mimeType = '',
    required this.onFullscreen,
    this.onDoubleTapZoom,
  });

  @override
  State<ImageContent> createState() => _ImageContentState();
}

class _ImageContentState extends State<ImageContent> {
  // The picture just sent from here is on screen already: nothing to ask.
  late bool _load = widget.autoLoad || widget.placeholder != null;
  int _attempt = 0;

  /// B5: width of the media block itself — the image's own declared width
  /// (`info.w`) once loading is on, capped by what the bubble can offer
  /// (the same 0.75×-screen the bubble Container allows, minus its 2px
  /// side padding); the not-loaded/failed placeholders get the same
  /// content-derived width but never shrink below 96px or grow past the
  /// 320px default when the event declares no dimensions. The old
  /// `width: double.infinity` made every media bubble — including a
  /// failed 1×1 image — stretch to the full feed width; the bubble now
  /// hugs this width instead.
  double _mediaWidth(BuildContext context) {
    final cap = widget.maxWidth;
    final w = _uncappedMediaWidth(context);
    return cap != null && w > cap ? cap : w;
  }

  double _uncappedMediaWidth(BuildContext context) {
    final avail = MediaQuery.sizeOf(context).width * 0.75 - 4;
    final infoW = widget.info?['w'];
    final intrinsic = infoW is num && infoW > 0 ? infoW.toDouble() : null;
    if (_load) {
      if (intrinsic == null) return avail;
      return intrinsic > avail ? avail : intrinsic;
    }
    const placeholderDefault = 320.0;
    final base = intrinsic ?? placeholderDefault;
    final floored = base < 96.0 ? 96.0 : base;
    return floored > avail ? avail : floored;
  }

  @override
  Widget build(BuildContext context) {
    final sizeStr = formatSize(widget.size);
    final image = _buildImage(context);
    final countStr = widget.imageCount > 1
        ? '${widget.imageCount} attachments'
        : '';
    final infoW = widget.info?['w'];
    final infoH = widget.info?['h'];
    final dimsStr = infoW is num && infoH is num
        ? '${infoW.toInt()} × ${infoH.toInt()} px'
        : '';
    final alt = widget.alt;
    final altStr = alt == null || alt.isEmpty || isUrl(alt)
        ? ''
        : alt;
    if (sizeStr.isEmpty &&
        countStr.isEmpty &&
        dimsStr.isEmpty &&
        altStr.isEmpty)
      return image;
    final captionStyle = TextStyle(
      fontSize: BCTokens.sizeMeta,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    // B5: caption rows sit inset from the bubble's left edge (the bubble
    // Container's own padding is only 2px for media), so the filename /
    // size / dimensions line reads as text inside the bubble.
    const captionPad = EdgeInsets.symmetric(horizontal: BCTokens.space8);
    final mediaW = _mediaWidth(context);
    return SizedBox(
      width: mediaW,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          image,
          if (altStr.isNotEmpty) ...[
            const SizedBox(height: 2),
            Padding(
              padding: captionPad,
              child: Text(altStr, style: captionStyle),
            ),
          ],
          if (sizeStr.isNotEmpty) ...[
            const SizedBox(height: 2),
            Padding(
              padding: captionPad,
              child: Text(sizeStr, style: captionStyle),
            ),
          ],
          if (dimsStr.isNotEmpty) ...[
            const SizedBox(height: 2),
            Padding(
              padding: captionPad,
              child: Text(dimsStr, style: captionStyle),
            ),
          ],
          if (countStr.isNotEmpty) ...[
            const SizedBox(height: 2),
            Padding(
              padding: captionPad,
              child: Text(countStr, style: captionStyle),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildImage(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final corners = BorderRadius.circular(8);
    final pending = widget.pending;
    if (pending != null) {
      return SizedBox(
        width: _mediaWidth(context),
        child: Semantics(
          image: true,
          label: widget.displayBody,
          child: ClipRRect(borderRadius: corners, child: pending),
        ),
      );
    }
    if (!_load) {
      // B5: the "tap to load" card is content-sized, not feed-wide — the
      // SizedBox is what gives the placeholder (and the error/loading cards
      // further down, which ask for `width: double.infinity` inside
      // BCMediaImage) their width; without it they stretch to the bubble's
      // full 0.75×-screen allowance.
      return SizedBox(
        width: _mediaWidth(context),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: () => setState(() => _load = true),
            child: Container(
              width: double.infinity,
              height: 120,
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              alignment: Alignment.center,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  BCIcon(
                    BCIcons.image,
                    size: 28,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n?.chatViewTapToLoadImageLabel ?? 'Tap to load image',
                    style: TextStyle(fontSize: BCTokens.sizeBodySmall),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    // REQ-THEME-019: this outer GestureDetector (long-press → save-image
    // sheet) is NOT converted this pass. It's onLongPress-only, same shape
    // as the sender-name copy actions elsewhere in this file, and the same
    // InkWell-keyboard-activation limitation applies (Enter/Space only ever
    // invokes `onTap`); on top of that, converting it would nest a SECOND
    // focusable InkWell directly around the one below (onTap/onDoubleTap,
    // which IS converted), producing two Tab stops for what's visually one
    // image. The inner GestureDetector (tap → fullscreen, double-tap →
    // zoom) is fixed instead — see its own comment below — which is the
    // actually-load-bearing, single most-used action here anyway. See
    // REQ-THEME-019.
    //
    // REQ-THEME-037: that "not converted" decision was about keyboard Tab
    // stops, a separate axis from this — this GestureDetector's own default
    // Semantics contribution has never carried a `label`, so it is its own,
    // separate, genuinely unlabeled actionable SemanticsNode (confirmed with
    // a real semantics-tree dump: sibling to, not merged with, "View full
    // image" below). Adding a label here does not add a Tab stop or touch
    // gesture wiring at all, so the tradeoff that ruled out full conversion
    // does not apply to it.
    void showSaveImageSheet() {
      bcHapticFeedback(); // REQ-PLAT-020
      showModalBottomSheet(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message:
                    l10n?.chatViewSaveImageTooltip ?? 'Save the image to disk',
                child: ListTile(
                  leading: const BCIcon(BCIcons.download),
                  title: Text(l10n?.imagePreviewSaveImage ?? 'Save image'),
                  onTap: () async {
                    Navigator.pop(ctx);
                    try {
                      final String saved;
                      final file = widget.imageFile;
                      if (file != null) {
                        final decryptedPath = await EncryptedMediaCache.resolve(
                          widget.jobId!,
                          file,
                        );
                        if (decryptedPath == null)
                          throw Exception('decrypt failed');
                        saved = await saveLocalFileToDisk(
                          decryptedPath,
                          suggestedName: widget.fileName,
                        );
                      } else {
                        saved = await saveImageToDisk(widget.imageUrl!);
                      }
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(content: Text(Localizations.of<L10n>(ctx, L10n)?.imagePreviewSavedTo(saved) ?? 'Saved to $saved')),
                        );
                      }
                    } catch (e) {
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(content: Text(Localizations.of<L10n>(ctx, L10n)?.imagePreviewFailedToSave('$e') ?? 'Failed to save image: $e')),
                        );
                      }
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      );
    }

    // B5: the loaded/attempting image is bounded by _mediaWidth — its own
    // declared size (capped by the feed) — so the bubble hugs the media
    // instead of stretching the image to the bubble's maximum width.
    return SizedBox(
      width: _mediaWidth(context),
      child: Semantics(
        label:
            l10n?.chatViewLongPressSaveImageLabel ?? 'Long-press to save image',
        onLongPress: showSaveImageSheet,
        child: GestureDetector(
          onLongPress: showSaveImageSheet,
          // REQ-THEME-037: this GestureDetector's own default Semantics
          // contribution has never carried a label, so — left at its default —
          // it is its own, separate, genuinely unlabeled actionable
          // SemanticsNode (confirmed with a real semantics-tree dump: a
          // duplicate of the outer Semantics above, not the same node as it, and
          // not merged with "View full image" further down either). Excluding
          // it loses nothing since the outer Semantics above already declares
          // the same onLongPress explicitly; this does not add or remove a Tab
          // stop or touch gesture wiring, so the tradeoff that ruled out full
          // Material/InkWell conversion above does not apply to it.
          excludeFromSemantics: true,
          child: ClipRRect(
            borderRadius: corners,
            child: BCHoverTip(
              semanticsTooltip: true,
              message: widget.onDoubleTapZoom != null
                  ? (maybeL10n(context)?.messageImageTapToViewZoom ?? 'Tap to view full image\nDouble-tap to zoom in\nLong-press to save image')
                  : (maybeL10n(context)?.messageImageTapToView ?? 'Tap to view full image\nLong-press to save image'),
              // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
              // touch only, invisible to keyboard focus traversal despite being
              // the only way to open the fullscreen viewer. Material + InkWell
              // is focusable and Enter/Space-activatable by default (firing
              // `onTap`; `onDoubleTap`'s zoom-in shortcut stays mouse/touch-
              // only, same tradeoff as the reaction chip/link span above).
              child: Semantics(
                button: true,
                label: l10n?.chatViewViewFullImageLabel ?? 'View full image',
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: widget.onFullscreen,
                    onDoubleTap: widget.onDoubleTapZoom,
                    child: KeyedSubtree(
                      key: ValueKey<int>(_attempt),
                      // B5: the SizedBox around the whole image widget (see
                      // _buildImage) now fixes this block's width — the
                      // image's declared size, capped by the feed — so
                      // `width: double.infinity` below fills THAT box instead
                      // of stretching the media bubble to the bubble
                      // Container's full 0.75×-screen allowance (the old
                      // REQ-MEDIA-008/FC #553 fill-the-bubble behavior,
                      // superseded by the content-width media bubble).
                      // Leaving `height` null makes Image compute it from the
                      // image's natural aspect ratio once `width` is fixed, so
                      // nothing is stretched or squeezed.
                      child: BCMediaImage(
                        underlay: widget.placeholder,
                        onShown: widget.onShown,
                        url: widget.imageUrl,
                        file: widget.imageFile,
                        jobId: widget.jobId,
                        fit: BoxFit.contain,
                        width: double.infinity,
                        errorBuilder: (_, _, _) {
                          final muted = Theme.of(
                            context,
                          ).colorScheme.onSurfaceVariant;
                          // REQ-CHAT-040 (issues #2539/#3268): a HEIC/HEIF photo
                          // sent from an iOS device has no built-in decoder in
                          // Flutter's `Image` widget on Android/Linux — retrying
                          // can never succeed there, so telling the user to "tap to
                          // retry" is actively misleading. Name the real cause
                          // instead once decoding has genuinely failed for one of
                          // those two mimetypes.
                          final isHeic =
                              widget.mimeType == 'image/heic' ||
                              widget.mimeType == 'image/heif';
                          return Tooltip(
                            message: isHeic
                                ? (maybeL10n(context)?.messageHeicUnsupportedTooltip ?? "This device can't display HEIC photos")
                                : (maybeL10n(context)?.messageImageLoadFailedTooltip ?? 'Failed to load image — tap to retry'),
                            child: InkWell(
                              onTap: isHeic
                                  ? null
                                  : () => setState(() => _attempt++),
                              child: Container(
                                width: double.infinity,
                                height: 120,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.surfaceContainerHigh,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: LayoutBuilder(
                                  builder: (context, box) {
                                    final errIcon = BCIcon(
                                      isHeic
                                          ? BCIcons.imageOff
                                          : BCIcons.refresh,
                                      size: 24,
                                      color: muted,
                                    );
                                    // A small box (a sticker): the two text
                                    // lines would wrap and overflow, so only
                                    // the icon is drawn; the tooltip and the
                                    // tap still carry the message.
                                    if (box.maxWidth < 140) return errIcon;
                                    return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    errIcon,
                                    const SizedBox(height: 4),
                                    Text(
                                      isHeic
                                          ? (maybeL10n(context)?.messageHeicUnsupportedTitle ?? 'HEIC photo not supported')
                                          : (maybeL10n(context)?.messageImageLoadFailedTitle ?? 'Image failed to load'),
                                      style: TextStyle(
                                        fontSize: BCTokens.sizeBodySmall,
                                        color: muted,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      isHeic
                                          ? (maybeL10n(context)?.messageHeicUnsupportedDetail ?? "This device can't decode HEIC images")
                                          : (maybeL10n(context)?.messageTapToRetry ?? 'Tap to retry'),
                                      style: TextStyle(
                                        fontSize: BCTokens.sizeMeta,
                                        fontStyle: FontStyle.italic,
                                        color: muted.withValues(alpha: 0.8),
                                      ),
                                    ),
                                  ],
                                    );
                                  },
                                ),
                              ),
                            ),
                          );
                        },
                        loadingBuilder: (context, child, progress) {
                          if (progress == null) return child;
                          return Container(
                            width: double.infinity,
                            height: 120,
                            decoration: BoxDecoration(
                              color: Theme.of(
                                context,
                              ).colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
