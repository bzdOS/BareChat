// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_TEXT_SPANS
/// purpose: Body text as spans: links, mentions, custom emoji, spoilers, search highlight.
// END_BUBBLE_TEXT_SPANS
import 'dart:async';

import 'package:barechat/barechat/ui/open_link.dart';
import 'package:barechat/barechat/ui/open_media.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/media_request.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/location_content.dart';
import 'package:barechat/barechat/ui/widgets/bubble/permalink.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_widgets.dart';
import 'package:barechat/barechat/features/open_external.dart';

// REQ-CHAT-037: `geo:` and a bare email-address alternative sit before
// the `@mention` alternative. Regex alternation with `.allMatches` always
// resolves to the *earliest possible starting index* across every
// alternative, so for "foo@example.com" the email alternative — which can
// start matching at 'f' — wins over the `@mention` alternative, which can
// only start at the '@' three characters later; the whole email is
// consumed as one token and the embedded '@' is never re-scanned as a
// mention. A real `@user:server` mention (no local-part chars before the
// '@') is untouched, since the email alternative requires at least one
// leading local-part character.
final linkRegExp = RegExp(
  r'(https?://[^\s<>()]+|matrix\.to/#/[^\s]+|geo:[^\s<>()]+|'
  r'matrix:(?:r|u|roomid)/[^\s<>()]+|'
  r'[\w][\w.+-]*@[\w-]+(?:\.[\w-]+)*\.[a-zA-Z]{2,}|'
  r'@[\w.=-]+(?::[^\s]+)?|#[\w.=-]+(?::[^\s]+)?)',
);

/// Every http(s) URL in [text], in order (REQ-CHAT-056: one preview card
/// per link, not just the first; @mentions, #aliases, geo: URIs and email
/// addresses are all skipped — none of them are fetchable web pages).
/// `.firstOrNull` gives the single "first URL" behavior the
/// linkPreviews-off collapsed hint still uses.
List<String> allUrls(String text) {
  final urls = <String>[];
  for (final m in linkRegExp.allMatches(text)) {
    final token = m.group(0)!;
    if (token.startsWith('http')) urls.add(token);
  }
  return urls;
}

/// Host (domain) of a URL token for the collapsed hint row, e.g.
/// 'https://news.example.org/x' -> 'news.example.org'.
String hostOf(String url) {
  final uri = Uri.tryParse(
    url.startsWith('matrix.to') ? 'https://$url' : url,
  );
  final host = uri?.host;
  if (host != null && host.isNotEmpty) return host;
  return url;
}

/// Open the device's mail client for a bare email address found in
/// message text (REQ-CHAT-037).
Future<void> _openEmail(BuildContext context, String email) =>
    sayIfNotOpened(context, openMailAddress(email));

List<TextSpan> highlightSpans(
  String text,
  String query,
  TextStyle base,
  BCPalette palette,
  Brightness brightness,
) {
  final result = <TextSpan>[];
  final lower = text.toLowerCase();
  final q = query.toLowerCase();
  var pos = 0;
  while (true) {
    final idx = lower.indexOf(q, pos);
    if (idx < 0) {
      result.add(TextSpan(text: text.substring(pos), style: base));
      break;
    }
    if (idx > pos)
      result.add(TextSpan(text: text.substring(pos, idx), style: base));
    result.add(
      TextSpan(
        text: text.substring(idx, idx + q.length),
        style: base.copyWith(
          backgroundColor: palette.amberHi.withValues(alpha: 0.7),
          // Dark ink on the amber highlight in light mode, the dark
          // surface in dark mode, so the match keeps its contrast.
          color: brightness == Brightness.dark ? palette.bg : palette.ink,
        ),
      ),
    );
    pos = idx + q.length;
  }
  return result;
}

int countOccurrences(String text, String query) {
  final lower = text.toLowerCase();
  final q = query.toLowerCase();
  if (q.isEmpty) return 0;
  var count = 0;
  var pos = 0;
  while (true) {
    final idx = lower.indexOf(q, pos);
    if (idx < 0) break;
    count++;
    pos = idx + q.length;
  }
  return count;
}

extension BubbleTextSpans on BCMessageBubbleInputs {
  /// REQ-CHAT-036 (#1705/#2246/#1790/#2031/#270): render `||spoiler||`
  /// segments as tap-to-reveal spans. [parseSpoilers] (ui/utils.dart)
  /// already masks them (black-on-black, matching the requirement's
  /// "hidden" half) but returns plain [TextSpan]s with no `recognizer`, so
  /// nothing could ever reveal one — this is the "clickable to reveal"
  /// half that was missing. Scoped to just this one call site
  /// (message_bubble.dart's own body rendering) rather than changing
  /// [parseSpoilers] itself: that function is shared with
  /// story_composer.dart/story_viewer.dart, whose own spoiler handling
  /// (and story_viewer_test.dart's coverage of it) isn't part of this
  /// requirement and is left untouched.
  List<InlineSpan> revealableSpoilerSpans(String text, TextStyle baseStyle) {
    final result = <InlineSpan>[];
    final pattern = RegExp(r'\|\|(.+?)\|\|');
    var lastEnd = 0;
    for (final match in pattern.allMatches(text)) {
      if (match.start > lastEnd) {
        result.add(
          TextSpan(
            text: text.substring(lastEnd, match.start),
            style: baseStyle,
          ),
        );
      }
      result.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: SpoilerReveal(text: match.group(1)!, style: baseStyle),
        ),
      );
      lastEnd = match.end;
    }
    if (lastEnd < text.length) {
      result.add(TextSpan(text: text.substring(lastEnd), style: baseStyle));
    }
    return result;
  }

  List<InlineSpan> _linkify(String text, TextStyle base, BuildContext context) {
    final result = <InlineSpan>[];
    var pos = 0;
    for (final m in linkRegExp.allMatches(text)) {
      if (m.start > pos)
        result.add(TextSpan(text: text.substring(pos, m.start), style: base));
      final token = m.group(0)!;
      result.add(_tappableSpan(token, base, context));
      pos = m.end;
    }
    if (pos < text.length)
      result.add(TextSpan(text: text.substring(pos), style: base));
    return result;
  }

  /// REQ-EMOJI-006/REQ-EMOJI-019: [_linkify] plus custom-emoji substitution
  /// — every plain-text run [_linkify] would otherwise leave untouched
  /// (URLs/mentions/aliases already became their own [WidgetSpan]s, and are
  /// deliberately NOT re-scanned for a `:shortcode:` inside them) is further
  /// expanded via [customEmojiSpans] (ui/utils.dart) for any known custom
  /// emoji it contains. Skips straight to plain [_linkify] when this room
  /// has no custom emoji at all — the overwhelmingly common case — so this
  /// never adds a real cost over the pre-existing behavior.
  List<InlineSpan> linkifyWithEmoji(
    String text,
    TextStyle base,
    BuildContext context,
  ) {
    if (customEmoji.isEmpty) return _linkify(text, base, context);
    final spans = <InlineSpan>[];
    for (final piece in _linkify(text, base, context)) {
      if (piece is TextSpan && piece.children == null && piece.text != null) {
        spans.addAll(
          customEmojiSpans(
            piece.text!,
            customEmoji,
            piece.style ?? base,
            (shortcode, mxcUrl) =>
                _customEmojiImageSpan(shortcode, mxcUrl, piece.style ?? base),
          ),
        );
      } else {
        spans.add(piece);
      }
    }
    return spans;
  }

  /// The actual inline visual for one resolved `:shortcode:` match: a small
  /// image sized off the surrounding text's own font size (so it scales
  /// with the user's text-size setting like any other inline glyph would),
  /// resolved through the same [resolveMxc] every other image in this
  /// bubble already uses. Falls back to the literal `:shortcode:` text (not
  /// a broken-image icon) on a load failure — a failed fetch shouldn't make
  /// the message harder to read than before this feature existed.
  WidgetSpan _customEmojiImageSpan(
    String shortcode,
    String mxcUrl,
    TextStyle base,
  ) {
    final size = (base.fontSize ?? 14) * 1.4;
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Tooltip(
        message: ':$shortcode:',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: BCTokens.space2),
          child: Image(
            image: MediaImage(resolveMxc(mxcUrl)),
            width: size,
            height: size,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => Text(':$shortcode:', style: base),
          ),
        ),
      ),
    );
  }

  /// Inline `<img src="mxc://...">` from a formatted_body, loaded through the
  /// same [resolveMxc] as custom emoji. Size comes from the tag's width/height
  /// (already clamped by parseHtmlToStyled) or a bounded default; a failed
  /// load falls back to the alt text.
  WidgetSpan htmlImageSpan(
    String mxcUrl,
    String alt,
    double? width,
    double? height,
  ) {
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: kHtmlImageMaxExtent,
          maxHeight: kHtmlImageMaxExtent,
        ),
        child: Image(
          image: MediaImage(resolveMxc(mxcUrl)),
          width: width,
          height: height,
          fit: BoxFit.contain,
          semanticLabel: alt.isEmpty ? null : alt,
          errorBuilder: (_, _, _) => Text(alt),
        ),
      ),
    );
  }

  /// Build a tappable span for a URL / @mention / #alias token. URLs open,
  /// mentions and aliases copy their text to the clipboard.
  WidgetSpan _tappableSpan(String token, TextStyle base, BuildContext context) {
    if (token.startsWith('@') || token.startsWith('#')) {
      // REQ-CHAT-010: render as a pill on a highlighted background (the
      // requirement's own verify step), not just bold/colored inline text.
      // On a colored (outgoing) bubble keep the onPrimary text/tint so it
      // stays readable; elsewhere use the theme primary accent.
      final theme = Theme.of(context);
      final onColored = base.color == theme.colorScheme.onPrimary;
      final pillFg = onColored ? base.color! : theme.colorScheme.primary;
      final pillBg = onColored
          ? theme.colorScheme.onPrimary.withValues(alpha: 0.18)
          : theme.colorScheme.primary.withValues(alpha: 0.14);
      return WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
        // touch only, invisible to keyboard focus traversal despite being
        // the only way to copy this mention/alias. Material + InkWell is
        // focusable and Enter/Space-activatable by default; the visible
        // Text is excluded from semantics so it doesn't duplicate into this
        // Semantics node's label.
        child: Semantics(
          button: true,
          label:
              Localizations.of<L10n>(context, L10n)?.chatViewCopyTokenLabel(token) ??
              'Copy $token',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _copyToken(context, token),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: BCTokens.space4, vertical: BCTokens.space2),
                decoration: BoxDecoration(
                  color: pillBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: ExcludeSemantics(
                  child: Text(
                    token,
                    style: base.copyWith(
                      color: pillFg,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    // REQ-CHAT-037: a `geo:` URI opens the map (via the same OpenStreetMap
    // link used for real m.location events); anything else that reached
    // here without an http(s)/matrix.to scheme is the bare-email
    // alternative, which opens the device's mail client via `mailto:`.
    final isGeo = token.startsWith('geo:');
    final isEmail =
        !isGeo &&
        !token.startsWith('http') &&
        !token.startsWith('matrix.to') &&
        !token.startsWith('matrix:');
    final actionLabel = isGeo
        ? 'Open location: $token'
        : isEmail
        ? 'Email: $token'
        : 'Open link: $token';
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
      // touch only, invisible to keyboard focus traversal despite being
      // the only way to open this link. Material + InkWell is focusable
      // and Enter/Space-activatable by default (which fires `onTap` — the
      // primary action; `onLongPress`'s "copy the raw token" shortcut stays
      // mouse/touch-only, same tradeoff sticker_manager.dart's tiles
      // already accepted for REQ-THEME-019). The visible Text is excluded
      // from semantics so it doesn't duplicate into this node's label.
      child: Semantics(
        button: true,
        label: actionLabel,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: () {
              if (isGeo) {
                openOsm(context, token);
              } else if (isEmail) {
                _openEmail(context, token);
              } else {
                _openUrl(context, token);
              }
            },
            onLongPress: () {
              bcHapticFeedback(); // REQ-PLAT-020
              _copyToken(context, token);
            },
            child: ExcludeSemantics(
              child: Text(
                token,
                style: base.copyWith(
                  color: BCPalette.of(context).blue,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Copy a tapped mention/alias to the clipboard and confirm via SnackBar.
  void _copyToken(BuildContext context, String token) {
    Clipboard.setData(ClipboardData(text: token));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            Localizations.of<L10n>(context, L10n)?.chatViewCopiedTokenMessage(token) ??
                'Copied $token',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  /// Open a tapped link. matrix.to permalinks to a room the user already
  /// joined open in-app; everything else goes to the external browser.
  /// FC #2722: open matrix.to permalinks in-app.
  /// REQ-MISC-005 (FC #154): when the permalink also names a specific
  /// event, that's threaded through as `?event=<id>` so the room lands on
  /// (and highlights) that exact message instead of just opening the room
  /// — see BCChatView.initialEventId, read back out in
  /// lib/config/routes.dart's `:roomid` route.
  /// REQ-CHAT-039: a permalink naming an event in THIS room (the one
  /// already on screen) calls [onJumpToEvent] directly instead of
  /// navigating — `context.go()` to the room's own current route only
  /// resets the initial-open jump's one-shot state on a real room change,
  /// so clicking the exact same permalink again while already viewing this
  /// room would otherwise silently do nothing (see onJumpToEvent's own doc
  /// comment). A different room still navigates via context.go as before.
  Future<void> _openUrl(BuildContext context, String url) async {
    if (url.startsWith('matrix:')) {
      final uri = Uri.tryParse(url);
      if (uri != null) followLink(GoRouter.of(context), uri);
      return;
    }
    final target = url.startsWith('matrix.to') ? 'https://$url' : url;
    final parsed = matrixToTarget(target);
    if (parsed != null &&
        BareChatBackend().rooms.any((r) => r.id == parsed.roomId)) {
      final eventId = parsed.eventId;
      if (permalinkTargetsCurrentRoomEvent(parsed, roomId) &&
          onJumpToEvent != null) {
        onJumpToEvent!(eventId!);
        return;
      }
      context.go(
        roomLocation(
          parsed.roomId,
          suffix: eventId == null
              ? ''
              : '?event=${Uri.encodeQueryComponent(eventId)}',
        ),
      );
      return;
    }
    await sayIfNotOpened(context, openWebAddress(target));
  }
}
