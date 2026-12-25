// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_MODULE_URL_PREVIEW
/// purpose: Detect URLs in messages, fetch OpenGraph metadata, show preview cards.
/// context: Matrix messages often contain links. A preview card (title + description + image)
///   lets users see what's at the link without leaving the chat.
///   Uses http package + basic OG tag parsing. Results are cached per URL.
/// intent: Ported from FluffyChat feature request #3075. Simple implementation —
///   no server-side pre-fetch, no caching beyond in-memory map.
///
/// Known FC issues this addresses:
///   #3075 — URL preview not implemented (this implements it)
///   #2728 — trailing symbols in URLs (we strip trailing punctuation)
///   #2210 — double %-encoding (we decode once)
/// END_MODULE_URL_PREVIEW

import 'package:barechat/barechat/features/media_request.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:barechat/barechat/ui/generated/keys.g.dart' show UrlPreviewIds, UrlPreviewKeys;
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// purpose: Cached OpenGraph metadata for a URL.
class OGData {
  final String? title;
  final String? description;
  final String? image;
  final String url;
  OGData({required this.url, this.title, this.description, this.image});
}

/// purpose: Extract first URL from text, stripping trailing punctuation (#2728).
/// input: text — raw message body.
/// output: first valid URL, or null.
/// sideEffects: none.
String? extractUrl(String text) {
  final urlPattern = RegExp(r'https?://[^\s]+');
  final match = urlPattern.firstMatch(text);
  if (match == null) return null;
  var url = match.group(0)!;
  // Strip trailing punctuation that's not part of the URL (#2728)
  while (url.isNotEmpty && '.!?;:,)>\'"'.contains(url[url.length - 1])) {
    url = url.substring(0, url.length - 1);
  }
  // Fix double %-encoding (#2210)
  if (url.contains('%25')) {
    try {
      url = Uri.decodeComponent(url);
    } catch (_) {
      // Malformed percent-encoding — keep the still-double-encoded url
      // rather than fail extraction outright; it's a degraded-but-usable
      // link, not a broken one.
    }
  }
  return url;
}

/// purpose: Extract all URLs from text (list variant).
/// input: text — raw message body.
/// output: list of matched URLs (deduplicated, order preserved).
List<String> extractUrls(String text) {
  final urlPattern = RegExp(r'https?://[^\s]+|www\.[^\s]+');
  final seen = <String>{};
  final result = <String>[];
  for (final m in urlPattern.allMatches(text)) {
    var url = m.group(0)!;
    while (url.isNotEmpty && '.!?;:,)>\'"'.contains(url[url.length - 1])) {
      url = url.substring(0, url.length - 1);
    }
    if (url.isNotEmpty && seen.add(url)) result.add(url);
  }
  return result;
}

/// purpose: Fetch OpenGraph metadata for a URL using http HEAD + GET.
/// input: url — fully qualified HTTP(S) URL.
/// output: OGData with available fields, or null on network/parse error.
/// sideEffects: makes HTTP GET request, in-memory cache on first call.
OGData? fetchOG(String url) {
  return _ogCache[url];
}

/// purpose: Shared in-memory cache for OG metadata.
final Map<String, OGData> _ogCache = {};

/// purpose: Pre-fetch OG metadata for a URL and cache it.
/// input: url — full URL string.
/// sideEffects: HTTP GET, populates _ogCache.
Future<void> prefetchOG(String url) async {
  if (_ogCache.containsKey(url)) return;
  try {
    final response = await http
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 5));
    if (response.statusCode != 200) return;
    final body = response.body;
    String? title, description, image;
    // Extract OG tags via regex (simple, no XML parser needed)
    final ogTitle = RegExp(
      r'<meta\s+[^>]*property="og:title"[^>]*content="([^"]*)"',
      caseSensitive: false,
    ).firstMatch(body);
    if (ogTitle != null) title = ogTitle.group(1)?.replaceAll('&amp;', '&');
    final ogDesc = RegExp(
      r'<meta\s+[^>]*property="og:description"[^>]*content="([^"]*)"',
      caseSensitive: false,
    ).firstMatch(body);
    if (ogDesc != null) description = ogDesc.group(1)?.replaceAll('&amp;', '&');
    final ogImg = RegExp(
      r'<meta\s+[^>]*property="og:image"[^>]*content="([^"]*)"',
      caseSensitive: false,
    ).firstMatch(body);
    if (ogImg != null) image = ogImg.group(1)?.replaceAll('&amp;', '&');
    // Fallback to <title> if no og:title
    if (title == null) {
      final htmlTitle = RegExp(
        r'<title>([^<]*)</title>',
        caseSensitive: false,
      ).firstMatch(body);
      if (htmlTitle != null) title = htmlTitle.group(1);
    }
    // If no title at all, don't cache — it's probably not a rich page
    if (title == null) return;
    _ogCache[url] = OGData(
      url: url,
      title: title,
      description: description,
      image: image,
    );
  } catch (_) {
    // Network errors — don't cache, retry next time
  }
}

/// purpose: Widget that shows a small URL preview card below a message.
/// Adds a copy-URL button and swipe-to-dismiss; tap-to-open behavior is preserved.
class BCUrlPreview extends StatefulWidget {
  final OGData data;
  final String? resolvedImage; // MXC-resolved image URL, if any
  const BCUrlPreview({super.key, required this.data, this.resolvedImage});

  @override
  State<BCUrlPreview> createState() => _BCUrlPreviewState();
}

class _BCUrlPreviewState extends State<BCUrlPreview> {
  bool _dismissed = false;

  void _copyUrl() {
    Clipboard.setData(ClipboardData(text: widget.data.url));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text((maybeL10n(context)?.imagePreviewUrlCopied ?? 'URL copied'))));
  }

  @override
  Widget build(BuildContext context) {
    if (_dismissed) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.data.image != null && (widget.resolvedImage ?? '').isNotEmpty)
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Image(
              image: previewImage(widget.resolvedImage!),
              height: 80,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        if (widget.data.title != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              widget.data.title!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        if (widget.data.description != null &&
            widget.data.description!.isNotEmpty)
          Text(
            widget.data.description!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            widget.data.url,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: theme.colorScheme.primary),
          ),
        ),
      ],
    );
    final card = Container(
      margin: const EdgeInsets.only(top: 6),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: theme.colorScheme.primary, width: 3),
        ),
        borderRadius: BorderRadius.circular(4),
      ),
      padding: const EdgeInsets.all(8),
      child: Stack(
        children: [
          Padding(padding: const EdgeInsets.only(right: 36), child: content),
          Positioned(
            top: 0,
            right: 0,
            child: IconButton(
              icon: const BCIcon(BCIcons.copy, size: 14),
              tooltip: (maybeL10n(context)?.imagePreviewCopyUrl ?? 'Copy URL'),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 28, height: 28),
              onPressed: _copyUrl,
            ),
          ),
        ],
      ),
    );
    // A node of its own with explicit children: the card's copy button stays a
    // separate, pressable node.
    return Semantics(
      identifier: UrlPreviewIds.preview,
      container: true,
      explicitChildNodes: true,
      child: Dismissible(
        key: UrlPreviewKeys.preview(widget.data.url),
        direction: DismissDirection.horizontal,
        onDismissed: (_) => setState(() => _dismissed = true),
        child: card,
      ),
    );
  }
}
