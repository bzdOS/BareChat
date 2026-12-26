// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_LINK_CARDS
/// purpose: The collapsed "Show preview" row and its minimal card.
// END_BUBBLE_LINK_CARDS
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'dart:async';

import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Collapsed link-preview toggle: when the room 'linkPreviews' setting is off,
/// a message with a URL shows a small muted hint row ('Show preview') instead
/// of the rich card. Tapping it expands the preview for this message only,
/// tracked in [_forcePreview].
class CollapsedLinkHint extends StatefulWidget {
  final String url;
  final String domain;
  final OGData? ogData;
  final String? resolvedImage;
  final bool outgoing;

  /// What a press on the link card does.
  final Future<void> Function(BuildContext context, String url) open;

  const CollapsedLinkHint({super.key, 
    required this.open,
    required this.url,
    required this.domain,
    this.ogData,
    this.resolvedImage,
    required this.outgoing,
  });

  @override
  State<CollapsedLinkHint> createState() => _CollapsedLinkHintState();
}

class _CollapsedLinkHintState extends State<CollapsedLinkHint> {
  bool _forcePreview = false;

  /// On-demand OG metadata for this one link, fetched only once the user taps
  /// 'Show preview'.
  ///
  /// With the `linkPreviews` setting off, ChatController.prefetchOGs() fetches
  /// nothing at all — deliberately, so that an unsolicited link can't make the
  /// client reveal the user's IP to its host (see prefetchOGs' doc comment).
  /// That leaves this widget as the only thing that may issue the request, and
  /// only for the single URL the user explicitly asked about.
  OGData? _onDemandOg;

  /// Fetch this link's OG metadata, if the parent didn't already supply it.
  Future<void> _revealPreview() async {
    setState(() => _forcePreview = true);
    if (widget.ogData != null || _onDemandOg != null) return;
    await prefetchOG(widget.url);
    if (!mounted) return;
    setState(() => _onDemandOg = fetchOG(widget.url));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final color = widget.outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    final og = widget.ogData ?? _onDemandOg;
    if (!_forcePreview) {
      return Tooltip(
        // FC: link previews are off for this room — this hint row is the only
        // affordance that reveals them for the current message, so explain
        // what tapping it does.
        message:
            l10n?.chatViewLinkPreviewOffTooltip ??
            'Link previews are off — tap to show this one',
        child: InkWell(
          onTap: _revealPreview,
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.only(top: BCTokens.space4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BCIcon(BCIcons.link, size: 13, color: color),
                const SizedBox(width: 4),
                Text(
                  l10n?.messageBubbleShowPreview(widget.domain) ??
                      'Show preview · ${widget.domain}',
                  style: TextStyle(fontSize: BCTokens.sizeBodySmall, color: color),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: BCTokens.space2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (og != null)
            BCUrlPreview(
              data: og,
              // An on-demand fetch's og:image comes straight out of a web
              // page's meta tag, so it is always a plain http(s) URL — which
              // is exactly what the parent's resolveMxc() would hand back
              // unchanged for the same value (resolveMxcUrl only rewrites
              // `mxc://`), so passing it through directly is equivalent.
              resolvedImage: widget.ogData != null
                  ? widget.resolvedImage
                  : og.image,
            )
          else
            _MinimalLinkCard(
              url: widget.url,
              domain: widget.domain,
              open: widget.open,
            ),
          InkWell(
            onTap: () => setState(() => _forcePreview = false),
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.only(top: BCTokens.space2),
              child: Text(
                l10n?.chatViewHidePreviewLabel ?? 'Hide preview',
                style: TextStyle(
                  fontSize: BCTokens.sizeMeta,
                  color: color,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Minimal fallback link card shown when 'linkPreviews' is off and no OG
/// metadata is available: domain + URL, tapping opens the link.
class _MinimalLinkCard extends StatelessWidget {
  final String url;
  final String domain;
  final Future<void> Function(BuildContext context, String url) open;
  const _MinimalLinkCard({
    required this.url,
    required this.domain,
    required this.open,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () => open(context, url),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: BCTokens.space10, vertical: BCTokens.space6),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            BCIcon(BCIcons.external, size: 14, color: theme.colorScheme.primary),
            const SizedBox(width: 6),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    domain,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: BCTokens.sizeBody,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  Text(
                    url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: BCTokens.sizeMeta,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
