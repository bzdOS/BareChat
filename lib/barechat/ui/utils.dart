// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_UI_UTILS
// purpose: Shared UI helpers — reaction suggestions, member sorting and name disambiguation, HTML-to-span rendering, presence and RTL detection.
// END_UI_UTILS

import 'dart:async' show Completer, Timer;
import 'dart:io' show File, Platform;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart'
    show CoreError, SessionClosedError;
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/linux_file_picker.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart' as intl;
import 'package:url_launcher/url_launcher.dart' as html_launcher;

/// REQ-FIND-005 (#57): what pressing Tab inside a search field with live
/// results should do — shared by in-chat search (chat_view.dart, jumping
/// between message matches) and the chat-list/forward-room-picker searches
/// (jumping the keyboard highlight between matching rooms), so all of
/// BareChat's search boxes agree on the same Tab semantics rather than each
/// reinventing it. [next]/[previous] mean "there's something to jump
/// between, actually jump"; [ignore] (not a Tab key, or no matches to jump
/// to) leaves Flutter's default focus traversal alone, so an empty search
/// still tabs away normally. Pure decision, testable without a live
/// backend/widget tree.
enum SearchTabAction { ignore, next, previous }

SearchTabAction searchTabAction({
  required bool isTabKeyDown,
  required bool hasMatches,
  required bool shiftPressed,
}) {
  if (!isTabKeyDown || !hasMatches) return SearchTabAction.ignore;
  return shiftPressed ? SearchTabAction.previous : SearchTabAction.next;
}

/// REQ-EMOJI-019 (#194/#284/#285/#585/#2598/#12/#2594): keyword → emoji map
/// used to make reaction suggestions notice what the message being reacted
/// to actually says, instead of only ever reflecting how often *this user*
/// has picked each emoji before (a real improvement, but not "contextual"
/// in the sense this requirement means). Deliberately simple substring
/// keyword matching rather than sentiment analysis/ML — this app has no NLP
/// dependency to justify pulling one in just for reaction suggestions, and
/// a small explicit map is honest about its own limits (won't catch
/// paraphrases) while still being a genuine content-based signal a fixed
/// or purely-frequency-based list never was. Checked in insertion order, so
/// entries earlier in the map win ties for a message matching more than one
/// keyword.
const Map<String, List<String>> contextualReactionKeywords = {
  'happy birthday': ['🎂', '🎉'],
  'birthday': ['🎂', '🎉'],
  'congrat': ['🎉', '👏'],
  'well done': ['👏', '🔥'],
  'good luck': ['🤞', '🍀'],
  'good morning': ['☀️', '👋'],
  'good night': ['🌙', '👋'],
  'welcome': ['👋', '🎉'],
  'thank you': ['🙏', '❤️'],
  'thanks': ['🙏', '❤️'],
  'love you': ['❤️', '🥰'],
  'miss you': ['❤️', '🥰'],
  'passed away': ['😢', '💔'],
  'rip': ['😢', '💔'],
  'sorry': ['😢', '🙏'],
  'sad': ['😢'],
  'lmao': ['😂', '🤣'],
  'lol': ['😂', '🤣'],
  'haha': ['😂'],
  'funny': ['😂'],
  'amazing': ['🔥', '👏'],
  'awesome': ['🔥', '👍'],
  'great job': ['🔥', '👏'],
  'no way': ['😮'],
  'omg': ['😮'],
  'wow': ['😮'],
};

/// Reaction suggestions keyed off [reactingToBody] (the message actually
/// being reacted to), not usage history. `?` is checked separately from
/// [contextualReactionKeywords] since it's punctuation, not a word. Empty
/// when [reactingToBody] is null/blank or matches nothing — callers should
/// backfill with [AppState.frequentReactions] in that case (see
/// [withContextualReactions]). Pure and hermetically testable.
List<String> contextualReactions(String? reactingToBody, {int take = 10}) {
  if (reactingToBody == null || reactingToBody.trim().isEmpty) return const [];
  final body = reactingToBody.toLowerCase();
  final result = <String>[];
  void addAll(Iterable<String> emoji) {
    for (final e in emoji) {
      if (!result.contains(e)) result.add(e);
    }
  }

  if (body.contains('?')) addAll(['🤔', '👍']);
  for (final entry in contextualReactionKeywords.entries) {
    if (body.contains(entry.key)) addAll(entry.value);
  }
  return result.length > take ? result.sublist(0, take) : result;
}

/// Blends [contextualReactions] (from the message actually being reacted
/// to) ahead of [frequent] (the user's own usage-frequency ranking, already
/// backfilled with sensible defaults by [AppState.frequentReactions]) —
/// contextual suggestions first since they're specific to *this* message,
/// then frequency fills any remaining slots up to [take]. Falls back to
/// [frequent] alone when there's nothing contextual to say (no message, or
/// no keyword match), so every existing call site keeps working exactly as
/// before when reacting outside of a specific message's context (e.g. the
/// composer's plain emoji-insertion picker).
List<String> withContextualReactions(
  String? reactingToBody,
  List<String> frequent, {
  int take = 10,
}) {
  final contextual = contextualReactions(reactingToBody, take: take);
  if (contextual.isEmpty) {
    return frequent.length > take ? frequent.sublist(0, take) : frequent;
  }
  final result = List<String>.of(contextual);
  for (final e in frequent) {
    if (result.length >= take) break;
    if (!result.contains(e)) result.add(e);
  }
  return result.length > take ? result.sublist(0, take) : result;
}

/// REQ-ROOM-004: which of the user's joined rooms are valid "Add to Space"
/// targets for [roomId] — every joined space ([BCRoom.isSpace]), except the
/// room itself (a room can't be added to itself) and any space that
/// already lists it as a child ([BCRoom.spaceChildren]), so the picker in
/// room_settings.dart never offers a no-op / self-referential choice. Pure
/// and hermetically testable — the actual `addSpaceChild` FFI round-trip is
/// covered live in tool/e2e_server_check.dart (see REQ-ROOM-002).
List<BCRoom> spacesEligibleFor(List<BCRoom> rooms, String roomId) => rooms
    .where(
      (r) => r.isSpace && r.id != roomId && !r.spaceChildren.contains(roomId),
    )
    .toList();

/// REQ-ROOM-026: sort a room's member list by Matrix power level, highest
/// first (Admin(100)/Moderator(50) before plain members(0)), so moderators
/// are easy to find at a glance instead of appearing in whatever order the
/// homeserver happened to return them. A `null` power level is treated as 0
/// (Matrix's own default). Ties break alphabetically by display name (falling
/// back to user id) for a stable, predictable order rather than depending on
/// the server's arbitrary within-power-level ordering. Pure and hermetically
/// testable — shared by member_list.dart and room_settings.dart so both
/// screens agree on the same order.
List<BCUser> sortMembersByPowerLevel(List<BCUser> members) {
  final sorted = [...members];
  sorted.sort((a, b) {
    final byPower = (b.powerLevel ?? 0).compareTo(a.powerLevel ?? 0);
    if (byPower != 0) return byPower;
    final aName = (a.displayName ?? a.userId).toLowerCase();
    final bName = (b.displayName ?? b.userId).toLowerCase();
    return aName.compareTo(bName);
  });
  return sorted;
}

/// purpose: Parse HTML to styled spans with bold/italic/links (#2578, #1816).
///   REQ-CHAT-022: also recognizes (and strips) a Telegram bridge's
///   `<tg-forward>`/`</tg-forward>` wrapper tag — a non-standard tag bridges
///   use to mark a forwarded message inline in `formatted_body` — so its
///   inner text renders normally instead of leaking the raw tag markup.
///   The "Forwarded" label itself comes from `_isForwarded` in
///   message_bubble.dart, which checks for this same tag.
///
///   REQ-CHAT-044 fix: this used to split on only `<b>/<i>/<a>/<tg-forward>`
///   and leave literally every other tag as visible text — a genuinely
///   broken render for very common Matrix HTML: `<br>` (line breaks, sent by
///   most other clients and required for "a link followed by two line
///   breaks" to render as two actual breaks rather than the literal text
///   "<br /><br />"), `<code>`/`<pre>` (this app's own [markdownToHtml]
///   output for `` `code` ``), `<del>`/`<s>`/`<strike>` (strikethrough,
///   also this app's own markdown output), `<ul>`/`<ol>`/`<li>` (bullet/
///   numbered lists), `<table>`/`<tr>`/`<td>`/`<th>` (tables), and
///   `<blockquote>` (this app's own "> quote" markdown output) all rendered
///   with raw angle-bracket tag soup visible instead of the formatting they
///   represent. Now a general tag-walker: every recognized tag toggles
///   state or emits a marker/break, and anything NOT recognized (`<span>`,
///   `<sup>`, footnote-reference markup, etc.) is dropped rather than
///   leaking its source — the exact same "unknown markup disappears rather
///   than showing through" contract [stripHtml] already gives the plain-text
///   pipeline, now shared by the rich-span pipeline that actually renders a
///   formatted message body in the timeline (BCMessageBubble's `hasFormatted`
///   branch, message_bubble.dart, which is what a non-empty
///   `formatted_body` actually goes through — not [parseHtmlToSpans], which
///   is a separate, narrower helper used only for search/caption contexts).
/// Tap recognizers for HTML links, one per URL and reused across rebuilds.
/// parseHtmlToStyled runs inside build(), where nothing can dispose what it
/// creates; a fresh recognizer per build would pile up. An idle recognizer
/// holds no timer or pointer route, so sharing one per URL (bounded, oldest
/// dropped) is safe: the closure only ever opens that one URL.
final Map<String, TapGestureRecognizer> _htmlLinkRecognizers = {};

TapGestureRecognizer _htmlLinkRecognizer(Uri uri) {
  final key = uri.toString();
  final existing = _htmlLinkRecognizers.remove(key);
  final r = existing ??
      (TapGestureRecognizer()
        ..onTap = () => html_launcher.launchUrl(
          uri,
          mode: html_launcher.LaunchMode.externalApplication,
        ));
  _htmlLinkRecognizers[key] = r; // re-insert: most recently used last
  if (_htmlLinkRecognizers.length > 256) {
    _htmlLinkRecognizers.remove(_htmlLinkRecognizers.keys.first);
  }
  return r;
}

/// Upper bound (logical pixels) for an `<img>` width/height taken from the
/// HTML attributes of a message; larger values are clamped to it.
const double kHtmlImageMaxExtent = 320;

/// Parses a positive pixel size from an `<img>` width/height attribute value
/// ("48", "48px", "48.5"); null when absent or unusable, otherwise clamped to
/// [1, [kHtmlImageMaxExtent]].
double? parseHtmlImageExtent(String? v) {
  if (v == null) return null;
  final m = RegExp(r'^\s*([0-9]+(?:\.[0-9]+)?)\s*(?:px)?\s*$').firstMatch(v);
  if (m == null) return null;
  final d = double.tryParse(m.group(1)!);
  if (d == null || d <= 0) return null;
  return d.clamp(1.0, kHtmlImageMaxExtent);
}

/// Renders [html] (Matrix `formatted_body`) as inline spans.
///
/// [imageSpan], when given, builds the inline picture for an `<img>` whose
/// `src` is an `mxc://` URI (width/height already clamped, null when the tag
/// has none). Per the Matrix spec any other `src` (http, https, data, ...) is
/// never loaded: only its alt text is shown. Without [imageSpan] an mxc image
/// also degrades to its alt text.
List<InlineSpan> parseHtmlToStyled(
  String html,
  TextStyle baseStyle, {
  InlineSpan Function(String mxcUrl, String alt, double? width, double? height)?
  imageSpan,
  // Link colour; callers with a BuildContext pass BCPalette.of(context).blue.
  Color? linkColor,
}) {
  final result = <InlineSpan>[];
  var bold = false, italic = false, link = false, strike = false, code = false;
  // Nesting stack of 'ul'/'ol' currently open; a parallel counter (only
  // pushed/popped alongside an 'ol' entry) tracks that list's next number,
  // so sibling/nested lists never share a counter.
  final listStack = <String>[];
  final olCounters = <int>[];
  var inTable = false;
  final tableRows = <List<String>>[];
  List<String>? currentRow;
  final cellBuffer = StringBuffer();

  String decodeEntities(String s) => s
      .replaceAllMapped(RegExp(r'&#(?:[xX]([0-9a-fA-F]+)|([0-9]+));'), (m) {
        final cp = int.tryParse(
          m.group(1) ?? m.group(2)!,
          radix: m.group(1) != null ? 16 : 10,
        );
        if (cp == null || cp <= 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) {
          return m.group(0)!;
        }
        return String.fromCharCode(cp);
      })
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&');

  // Link scheme allowlist: only these are tappable; anything else
  // (javascript:, data:, file:, ...) renders as plain text.
  Uri? safeHref(String? href) {
    if (href == null) return null;
    final u = Uri.tryParse(decodeEntities(href).trim());
    if (u == null) return null;
    const ok = {'http', 'https', 'mailto', 'matrix'};
    return ok.contains(u.scheme.toLowerCase()) ? u : null;
  }

  Color? parseColor(String? v) {
    if (v == null) return null;
    final m = RegExp(r'^#([0-9a-fA-F]{6})$').firstMatch(v.trim());
    if (m == null) return null;
    final rgb = int.parse(m.group(1)!, radix: 16);
    return Color.fromARGB(
      255,
      (rgb >> 16) & 255,
      (rgb >> 8) & 255,
      rgb & 255,
    );
  }

  // Font scale of the heading currently open (h1-h6); every level is larger
  // than body text, h1 the largest.
  double? headingScale;
  const headingScales = {1: 1.6, 2: 1.45, 3: 1.3, 4: 1.2, 5: 1.1, 6: 1.05};

  Uri? linkUri;
  final colorStack = <Color?>[];
  Color? currentColor() {
    for (var i = colorStack.length - 1; i >= 0; i--) {
      if (colorStack[i] != null) return colorStack[i];
    }
    return null;
  }

  void addBreak() {
    // Nothing emitted yet (this tag opened the message) — skip the break so
    // a leading `<p>`/`<pre>`/`<table>`/... doesn't start the message with a
    // blank line for no reason.
    if (inTable || result.isEmpty) return;
    result.add(TextSpan(text: '\n', style: baseStyle));
  }

  void addMarker(String text) {
    if (inTable) return;
    result.add(TextSpan(text: text, style: baseStyle));
  }

  for (final token in RegExp(
    r'<[^>]+>|[^<]+',
  ).allMatches(html).map((m) => m.group(0)!)) {
    if (!token.startsWith('<')) {
      // FC #3289: collapse visible whitespace from HTML formatting.
      var text = decodeEntities(
        token,
      ).replaceAll(RegExp(r'[ \t]+'), ' ').replaceAll(' \n', '\n');
      if (text.isEmpty) continue;
      if (inTable) {
        cellBuffer.write(text);
        continue;
      }
      if (link) {
        // FC #2728: strip trailing punctuation from link display text.
        text = text.replaceFirst(RegExp(r'[.,;:!?)]+$'), '');
      }
      result.add(
        TextSpan(
          text: text,
          style: baseStyle.copyWith(
            fontWeight: bold ? FontWeight.w700 : baseStyle.fontWeight,
            fontStyle: italic ? FontStyle.italic : baseStyle.fontStyle,
            fontSize: headingScale == null
                ? baseStyle.fontSize
                : (baseStyle.fontSize ?? 14) * headingScale!,
            decoration: TextDecoration.combine([
              if (link && linkUri != null) TextDecoration.underline,
              if (strike) TextDecoration.lineThrough,
            ]),
            color: link && linkUri != null
                ? (linkColor ?? BCTokens.light.blue)
                : (currentColor() ?? baseStyle.color),
            fontFamily: code ? BCTokens.fontMono : baseStyle.fontFamily,
          ),
          recognizer: link && linkUri != null
              ? _htmlLinkRecognizer(linkUri!)
              : null,
        ),
      );
      continue;
    }
    final tag = token.toLowerCase();
    if (tag == '<b>' || tag == '<strong>') {
      bold = true;
      continue;
    }
    if (tag == '</b>' || tag == '</strong>') {
      bold = false;
      continue;
    }
    if (tag == '<i>' || tag == '<em>') {
      italic = true;
      continue;
    }
    if (tag == '</i>' || tag == '</em>') {
      italic = false;
      continue;
    }
    if (tag == '<del>' || tag == '<s>' || tag == '<strike>') {
      strike = true;
      continue;
    }
    if (tag == '</del>' || tag == '</s>' || tag == '</strike>') {
      strike = false;
      continue;
    }
    if (tag == '<a' || tag.startsWith('<a ') || tag.startsWith('<a>')) {
      link = true;
      linkUri = safeHref(
        RegExp('href\\s*=\\s*["\']([^"\']*)["\']', caseSensitive: false)
            .firstMatch(token)
            ?.group(1),
      );
      continue;
    }
    if (tag == '</a>') {
      link = false;
      linkUri = null;
      continue;
    }
    if (RegExp(r'^<h[1-6][\s>]').hasMatch(tag)) {
      addBreak();
      bold = true;
      headingScale = headingScales[int.parse(tag[2])];
      continue;
    }
    if (RegExp(r'^</h[1-6]>').hasMatch(tag)) {
      bold = false;
      headingScale = null;
      addBreak();
      continue;
    }
    if (tag.startsWith('<hr')) {
      addBreak();
      addMarker('────────');
      addBreak();
      continue;
    }
    if (tag == '<img' || tag.startsWith('<img ') || tag.startsWith('<img/')) {
      if (inTable) continue;
      String? attr(String name) => RegExp(
        '(?:^|\\s)$name\\s*=\\s*["\']([^"\']*)["\']',
        caseSensitive: false,
      ).firstMatch(token)?.group(1);
      final alt = decodeEntities(attr('alt') ?? '').trim();
      final src = decodeEntities(attr('src') ?? '').trim();
      if (imageSpan != null && src.toLowerCase().startsWith('mxc://')) {
        result.add(
          imageSpan(
            src,
            alt,
            parseHtmlImageExtent(attr('width')),
            parseHtmlImageExtent(attr('height')),
          ),
        );
      } else if (alt.isNotEmpty) {
        result.add(TextSpan(text: alt, style: baseStyle));
      }
      continue;
    }
    if (tag.startsWith('<span') || tag.startsWith('<font')) {
      final m = RegExp(
        r'(?:data-mx-color|color)\s*=\s*[\x22\x27]([^\x22\x27]*)[\x22\x27]',
        caseSensitive: false,
      ).firstMatch(token);
      colorStack.add(parseColor(m?.group(1)));
      continue;
    }
    if (tag == '</span>' || tag == '</font>') {
      if (colorStack.isNotEmpty) colorStack.removeLast();
      continue;
    }
    if (tag.startsWith('<tg-forward')) continue;
    if (tag == '</tg-forward>') continue;
    if (tag == '<code>') {
      code = true;
      continue;
    }
    if (tag == '</code>') {
      code = false;
      continue;
    }
    if (tag == '<pre>') {
      code = true;
      addBreak();
      continue;
    }
    if (tag == '</pre>') {
      code = false;
      addBreak();
      continue;
    }
    if (tag.startsWith('<br')) {
      addBreak();
      continue;
    } // <br>, <br/>, <br />
    if (tag == '<p>' ||
        tag == '<div>' ||
        tag == '<blockquote>' ||
        tag == '</p>' ||
        tag == '</div>' ||
        tag == '</blockquote>') {
      addBreak();
      continue;
    }
    // No addBreak() on <ul>/<ol> themselves — <li> below already breaks
    // before every item (including the first), so adding one here too would
    // just double up into a blank line before the list's first item.
    if (tag == '<ul>') {
      listStack.add('ul');
      continue;
    }
    if (tag == '<ol>') {
      listStack.add('ol');
      olCounters.add(0);
      continue;
    }
    if (tag == '</ul>') {
      if (listStack.isNotEmpty) listStack.removeLast();
      continue;
    }
    if (tag == '</ol>') {
      if (listStack.isNotEmpty) listStack.removeLast();
      if (olCounters.isNotEmpty) olCounters.removeLast();
      continue;
    }
    if (tag == '<li>') {
      addBreak();
      if (listStack.isNotEmpty &&
          listStack.last == 'ol' &&
          olCounters.isNotEmpty) {
        olCounters[olCounters.length - 1] += 1;
        addMarker('${olCounters.last}. ');
      } else {
        addMarker('• ');
      }
      continue;
    }
    if (tag == '</li>') continue;
    if (tag == '<table>') {
      inTable = true;
      tableRows.clear();
      addBreak();
      continue;
    }
    if (tag == '<tr>') {
      currentRow = [];
      cellBuffer.clear();
      continue;
    }
    if (tag == '</tr>') {
      if (currentRow != null) tableRows.add(currentRow);
      currentRow = null;
      continue;
    }
    if (tag == '<td>' || tag == '<th>') {
      cellBuffer.clear();
      continue;
    }
    if (tag == '</td>' || tag == '</th>') {
      currentRow?.add(cellBuffer.toString().trim());
      cellBuffer.clear();
      continue;
    }
    if (tag == '</table>') {
      inTable = false;
      if (tableRows.isNotEmpty) result.add(_tableSpan(tableRows, baseStyle));
      tableRows.clear();
      continue;
    }
    // Any other/unrecognized tag (<span>, <sup>, a footnote-reference
    // anchor, etc.) is dropped rather than leaking its raw markup — same
    // "unknown tag disappears" contract as stripHtml.
  }
  return result;
}

/// REQ-CHAT-044: renders a parsed `<table>` (already reduced to plain
/// per-cell strings by [parseHtmlToStyled]) as a monospace, column-aligned
/// text grid — not a real flexible Table widget, but genuinely visible
/// tabular structure (aligned columns, one row per line) instead of either
/// raw `<table>/<tr>/<td>` tag soup or every cell's text silently flattened
/// together with no column/row structure at all.
TextSpan _tableSpan(List<List<String>> rows, TextStyle baseStyle) {
  final colCount = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);
  final widths = List<int>.filled(colCount, 0);
  for (final row in rows) {
    for (var i = 0; i < row.length; i++) {
      if (row[i].length > widths[i]) widths[i] = row[i].length;
    }
  }
  final gridText = rows
      .map(
        (row) => List.generate(
          colCount,
          (i) => (i < row.length ? row[i] : '').padRight(widths[i]),
        ).join(' | '),
      )
      .join('\n');
  return TextSpan(
    text: '$gridText\n',
    style: baseStyle.copyWith(fontFamily: BCTokens.fontMono),
  );
}

/// Bridge name for a bridged/ghost Matrix user id, or null for a normal
/// user id. Bridged ghost users use `@_<bridge>_<remoteId>:<server>` ids —
/// the convention most Matrix bridges (mautrix-*, matrix-appservice-*) use
/// for puppeted remote users, e.g. `@_telegram_12345:example.org`.
/// Shared by message_bubble.dart's bridged-sender "via `<bridge>`" label and
/// by story_visibility_settings.dart's "this looks like a bridged account"
/// invite warning (REQ-MISC-018, FC #272) — one heuristic, one place. This
/// is the only bot/bridge signal that exists anywhere in this codebase
/// today; there's no equivalent "is a bot" marker to detect the other half
/// of FC #272's complaint.
String? bridgeNameFromUserId(String? userId) {
  if (userId == null) return null;
  final local = userId.contains(':')
      ? userId.substring(0, userId.indexOf(':'))
      : userId;
  if (!local.startsWith('@_')) return null;
  final parts = local.substring(2).split('_');
  if (parts.length < 2) return null;
  final bridge = parts.first;
  return bridge.isEmpty ? null : bridge;
}

/// REQ-CHAT-060/REQ-MISC-003: color for a Matrix presence string, or null
/// when [presence] is null/empty/unrecognized — the caller renders no dot
/// at all in that case, rather than a misleading "offline" for "unknown".
/// Shared by message_bubble.dart's sender-avatar presence dot and
/// chat_list_item.dart's direct-chat presence dot (REQ-MISC-003, FC #784)
/// so both render the exact same color for the exact same states.
Color? presenceColor(String? presence, BCPalette palette) {
  switch (presence) {
    case 'online':
      return palette.acc; // green
    case 'unavailable':
      return palette.amberHi; // amber ("away")
    case 'offline':
      return palette.slate; // grey
    default:
      return null;
  }
}

String presenceLabel(String? presence, [L10n? l10n]) {
  switch (presence) {
    case 'online':
      return l10n?.presenceOnline ?? 'Online';
    case 'unavailable':
      return l10n?.presenceAway ?? 'Away';
    case 'offline':
      return l10n?.presenceOffline ?? 'Offline';
    default:
      return '';
  }
}

/// REQ-MISC-010 (FC #2827/#991): resolve [userId]'s displayed name honoring
/// a purely-local, client-side nickname override ahead of [fallback] (the
/// room-member display name when known, else `shortSenderId(userId)`).
/// Pure/directly testable — real call sites pass
/// `AppState().nicknames`; [nicknames] is never read as a global here so
/// this has no dependency on a live backend or SharedPreferences.
String resolveNickname(
  String? userId,
  Map<String, String> nicknames,
  String fallback,
) {
  if (userId == null) return fallback;
  final nickname = nicknames[userId];
  return (nickname != null && nickname.isNotEmpty) ? nickname : fallback;
}

/// Name shown for [userId] wherever a sender is named: local nickname, then
/// the room-member display name from [memberNames], then the localpart.
String displayNameFor(
  String? userId,
  Map<String, String> nicknames,
  Map<String, String> memberNames,
) {
  final dn = userId == null ? null : memberNames[userId];
  return resolveNickname(
    userId,
    nicknames,
    (dn != null && dn.isNotEmpty) ? dn : shortSenderId(userId ?? ''),
  );
}

/// FC #63/#3302: detect if a string is predominantly RTL (Arabic, Hebrew, etc.)
bool isRtlText(String text) {
  // Asked of every bubble's body as it is built: one pass over the code
  // units, nothing allocated. Every range is below the surrogates, so a
  // character outside the basic plane counts as neither.
  var rtl = 0, ltr = 0;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if ((c >= 0x0590 && c <= 0x08FF) || // Hebrew, Arabic, Persian, Urdu
        (c >= 0xFB1D && c <= 0xFDFD) ||
        (c >= 0xFE70 && c <= 0xFEFC)) {
      rtl++;
    } else if ((c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5A) ||
        (c >= 0x61 && c <= 0x7A)) {
      ltr++;
    }
  }
  return rtl > 0 && rtl > ltr;
}

/// purpose: Detect and render spoiler text ||like this|| as click-to-reveal.
List<TextSpan> parseSpoilers(String text, TextStyle baseStyle) {
  final result = <TextSpan>[];
  final pattern = RegExp(r'\|\|(.+?)\|\|');
  var lastEnd = 0;
  for (final match in pattern.allMatches(text)) {
    if (match.start > lastEnd) {
      result.add(
        TextSpan(text: text.substring(lastEnd, match.start), style: baseStyle),
      );
    }
    result.add(
      TextSpan(
        text: match.group(1),
        style: baseStyle.copyWith(
          // Fixed on purpose: an opaque black bar hides the spoiler text in
          // every theme (also over the black full-screen story viewer).
          backgroundColor: BCTokens.dark.oledBg0,
          color: Colors.transparent,
        ),
      ),
    );
    lastEnd = match.end;
  }
  if (lastEnd < text.length) {
    result.add(TextSpan(text: text.substring(lastEnd), style: baseStyle));
  }
  return result;
}

/// REQ-EMOJI-006/REQ-EMOJI-019 (MSC2545 "Image Packs"): the *candidate*
/// finder for a `:shortcode:`-style custom-emoji token in message body
/// text — deliberately broad/syntax-only (1-64 letters/digits/`_`/`+`/`-`
/// between two colons), not restricted to any particular room's actual
/// known shortcodes. That's intentional: [customEmojiSpans] only ever
/// substitutes a match that is ALSO a real key in the caller's shortcode →
/// mxc map, so ordinary colon-delimited text that merely looks
/// shortcode-shaped (a timestamp like "12:30:45", `C:\path:thing`, ...)
/// is never affected by this regex being broad — it just never resolves to
/// anything, and passes through completely unchanged as plain text, same
/// as if this feature didn't exist at all.
final RegExp customEmojiShortcodeRegExp = RegExp(r':[a-zA-Z0-9_+-]{1,64}:');

/// True when [text] contains at least one `:shortcode:` token that is a
/// known key in [emojiMap] — the single gate `BCMessageBubble` uses to
/// decide whether a message body needs the richer (span-based) renderer at
/// all. Keeping this a fast, separate check (rather than always routing
/// every body through the spans path) means a room with no custom emoji
/// pack, or a message that just happens not to use one, keeps the ordinary
/// plain-text rendering (`_ExpandableText`'s truncation/"Show more", RTL
/// detection, selectable emoji-only bodies) completely unchanged.
bool hasCustomEmojiMatch(String text, Map<String, String> emojiMap) {
  if (emojiMap.isEmpty) return false;
  for (final m in customEmojiShortcodeRegExp.allMatches(text)) {
    final token = m.group(0)!;
    if (emojiMap.containsKey(token.substring(1, token.length - 1))) {
      return true;
    }
  }
  return false;
}

/// Splits [text] into inline spans, replacing every `:shortcode:` token
/// that is a known key in [emojiMap] (shortcode → `mxc://` URL, e.g. from
/// `parseCustomEmojiPack` in chat_controller.dart) with whatever
/// [imageSpan] builds for it; everything else — including a
/// shortcode-*shaped* token with no match in [emojiMap] (an unknown or
/// misspelled emoji, or just coincidental colon-wrapped text) — passes
/// through completely untouched as an ordinary [TextSpan] with [style],
/// exactly like the surrounding plain text. A pure function (no
/// BuildContext/widget needed), so both the substitution itself and the
/// "unknown shortcode stays plain text" fallback are directly
/// unit-testable without pumping a widget tree.
List<InlineSpan> customEmojiSpans(
  String text,
  Map<String, String> emojiMap,
  TextStyle style,
  InlineSpan Function(String shortcode, String mxcUrl) imageSpan,
) {
  if (emojiMap.isEmpty) return [TextSpan(text: text, style: style)];
  final result = <InlineSpan>[];
  var pos = 0;
  for (final m in customEmojiShortcodeRegExp.allMatches(text)) {
    final token = m.group(0)!;
    final shortcode = token.substring(1, token.length - 1);
    final url = emojiMap[shortcode];
    if (url == null) continue; // shortcode-shaped, but not a known emoji
    if (m.start > pos) {
      result.add(TextSpan(text: text.substring(pos, m.start), style: style));
    }
    result.add(imageSpan(shortcode, url));
    pos = m.end;
  }
  if (pos < text.length) {
    result.add(TextSpan(text: text.substring(pos), style: style));
  }
  return result.isEmpty ? [TextSpan(text: text, style: style)] : result;
}

/// purpose: Parse HTML to styled TextSpan, preserving <code> monospace (#2582).
/// input: html — raw HTML string from Matrix formatted_body.
/// output: TextSpan with monospace for code blocks.
List<TextSpan> parseHtmlToSpans(String html) {
  final result = <TextSpan>[];
  // Split by <pre><code> or <code> tags
  final parts = html.split(RegExp(r'</?(?:pre|code|/pre|/code)>'));
  var inCode = false;
  for (final part in parts) {
    if (part.trim().isEmpty) continue;
    final stripped = part
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
    if (stripped.trim().isEmpty) {
      inCode = !inCode;
      continue;
    }
    result.add(
      TextSpan(
        text: stripped,
        style: TextStyle(
          fontFamily: inCode ? BCTokens.fontMono : null,
          fontSize: inCode ? 13 : null,
        ),
      ),
    );
    inCode = !inCode;
  }
  // Fallback: if no code tags detected, strip HTML as plain text
  if (result.isEmpty) {
    result.add(TextSpan(text: stripHtml(html)));
  }
  return result;
}

/// purpose: Strip HTML tags, preserve meaningful whitespace (#3289).
///   Converts <br> to newlines, handles nested tags, decodes entities.
/// input: html — raw HTML string from Matrix formatted_body.
/// output: plain text with basic formatting preserved.
/// sideEffects: none.
String stripHtml(String html) {
  // Convert block-level tags to newlines first
  var result = html
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(
        RegExp(r'</(p|div|h[1-6]|li|blockquote|tr)>', caseSensitive: false),
        '\n',
      )
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ');
  // Collapse multiple spaces but preserve newlines
  result = result
      .split('\n')
      .map((l) => l.replaceAll(RegExp(r' +'), ' ').trim())
      .join('\n');
  return result.trim();
}

/// Convert lightweight markdown to Matrix HTML (bold, italic, strike, code, quotes).
/// Returns null if no markdown detected (plain text send is cheaper).
String? markdownToHtml(String text) {
  var out = text;
  final before = out;
  out = out
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
  out = out.replaceAllMapped(RegExp(r'\*\*(.+?)\*\*'), (m) => '<b>${m[1]}</b>');
  out = out.replaceAllMapped(
    RegExp(r'(?<!\*)\*([^*\n]+)\*(?!\*)'),
    (m) => '<i>${m[1]}</i>',
  );
  out = out.replaceAllMapped(RegExp(r'~~(.+?)~~'), (m) => '<del>${m[1]}</del>');
  out = out.replaceAllMapped(
    RegExp(r'`([^`\n]+)`'),
    (m) => '<code>${m[1]}</code>',
  );
  out = out.replaceAllMapped(
    RegExp(r'^&gt; (.+)$', multiLine: true),
    (m) => '<blockquote>${m[1]}</blockquote>',
  );
  // REQ-CHAT-044: GFM-style pipe tables ("| a | b |" header, a
  // dashes-only separator row, 0+ data rows) -> a real `<table>` so
  // parseHtmlToStyled renders an aligned grid instead of the literal pipe
  // characters. Runs last, on the already-escaped/already-converted `out`
  // — exactly like <b>/<i>/<del>/<code>/<blockquote> above, this inserts
  // its own literal tags after escaping, so they're never re-escaped.
  out = convertMarkdownTables(out);
  if (out == before) return null;
  return out;
}

/// REQ-CHAT-044: pulled out of [markdownToHtml] so the table-detection
/// logic is independently unit-testable. Scans [text] line by line for a
/// GFM pipe-table (a row containing `|`, immediately followed by a
/// dashes/colons-only separator row like `|---|---|` or `:-:|:-:`), and
/// replaces that block — header, separator, and every contiguous following
/// row that still contains a `|` — with `<table><tr><th>...</th></tr>
/// <tr><td>...</td></tr>...</table>`. Lines outside any such block pass
/// through completely unchanged. A no-op (returns [text] itself) when no
/// table pattern is found, so callers can cheaply check `result == text`.
String convertMarkdownTables(String text) {
  if (!text.contains('|')) return text;
  final lines = text.split('\n');
  final separatorRow = RegExp(
    r'^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)+\|?\s*$',
  );
  List<String> splitRow(String line) {
    var l = line.trim();
    if (l.startsWith('|')) l = l.substring(1);
    if (l.endsWith('|')) l = l.substring(0, l.length - 1);
    return l.split('|').map((c) => c.trim()).toList();
  }

  final out = <String>[];
  var changed = false;
  var i = 0;
  while (i < lines.length) {
    final header = lines[i];
    final looksLikeHeader = header.contains('|') && header.trim().isNotEmpty;
    final hasSeparator =
        looksLikeHeader &&
        i + 1 < lines.length &&
        separatorRow.hasMatch(lines[i + 1]);
    if (!hasSeparator) {
      out.add(header);
      i++;
      continue;
    }
    final headerCells = splitRow(header);
    final dataRows = <List<String>>[];
    var j = i + 2;
    while (j < lines.length &&
        lines[j].contains('|') &&
        lines[j].trim().isNotEmpty) {
      dataRows.add(splitRow(lines[j]));
      j++;
    }
    final table = StringBuffer('<table><tr>');
    for (final cell in headerCells) {
      table.write('<th>$cell</th>');
    }
    table.write('</tr>');
    for (final row in dataRows) {
      table.write('<tr>');
      for (final cell in row) {
        table.write('<td>$cell</td>');
      }
      table.write('</tr>');
    }
    table.write('</table>');
    out.add(table.toString());
    changed = true;
    i = j;
  }
  return changed ? out.join('\n') : text;
}

/// Wrap a [TextField] (or any other widget subtree) so its
/// `attributedValue` is not exposed in the platform accessibility
/// tree. Used for every password-typed field in the app — `obscureText:
/// true` only affects visual rendering, while a TalkBack / AT-SPI
/// dump still includes the actual text via `attributedValue` (the
/// field reports itself as "isTextField" with the real value).
///
/// VALUE-ONLY hiding (a11y-fix follow-up to REQ-SEC-PWD-001). The
/// first implementation was `Semantics(excludeSemantics: true)` with
/// no own node, which the engine renders as a fully hidden subtree:
/// the field was announced as NOTHING — no label, no rect, no
/// actions — and any control inside its subtree (the login screen's
/// show/hide-password button) vanished with it. That contradicted
/// this helper's own doc contract and the a11y-fix ledger. The
/// wrapper now emits ONE container node and drops only the
/// descendants: the field stays findable and readable by label, its
/// geometry stays visible, and only the value is gone.
///
/// [label] is required in practice (the field's own InputDecoration
/// label lives INSIDE the dropped subtree and would be lost) — every
/// call site passes the same ARB string its field uses for
/// labelText. [tapFocuses], when given, restores activation: with the
/// child excluded the field's own tap action is dropped too, so a
/// screen-reader double-tap would land on a dead node; the wrapper
/// forwards the semantic tap to the field's [FocusNode]. Testers who
/// drive the app through `ext.barechat.semantics` (or
/// `scripts/devctl.py` over VM Service / HTTP) see exactly this node —
/// id, rect, label, actions — never the current value.
Widget hideValueFromSemantics({
  String? label,
  FocusNode? tapFocuses,
  ValueChanged<String>? setText,
  String? identifier,
  required Widget child,
}) {
  // The wrapper is the field's ONLY node in the platform tree (the child is
  // excluded), so it has to carry everything an addressable text field needs.
  //
  // Without `focusable`/`focused` bound to [tapFocuses] the node announced
  // itself as a text field but was not focusable, and on Android it did not
  // reach the accessibility tree AT ALL: the login form exposed a single
  // EditText (the username) and the password field had no node whatsoever, so
  // neither a screen reader nor `uiautomator` could reach it and no tap or
  // key event could move focus into it. Binding the focus state makes the node
  // real: it appears, it is focusable, and activating it forwards focus to the
  // field. The VALUE stays hidden, which is the whole point of this helper —
  // `label` is announced, the current text never is.
  Widget buildNode() => Semantics(
    container: true,
    excludeSemantics: true,
    textField: true,
    identifier: identifier,
    label: label,
    focusable: tapFocuses != null,
    focused: tapFocuses?.hasFocus ?? false,
    onTap: tapFocuses == null ? null : () => tapFocuses.requestFocus(),
    // A text field node that cannot be SET is a node automation has to drive
    // blind: `uiautomator`, a screen reader and `scripts/devctl.py set-text`
    // all deliver new text through this action. Without it the node looked
    // like a field and silently refused input. Handing the text to the
    // caller's [setText] keeps the write path identical to typing, and keeps
    // the value out of the tree as well: the child that would report it is
    // the one excluded above, so nothing written here is ever read back out.
    onSetText: setText,
    child: child,
  );

  // `focused` is a snapshot, and a tap on a device changes the FocusNode
  // WITHOUT rebuilding the screen around it — so a snapshot taken when the
  // node was built says "not focused" forever, and the one node that is
  // supposed to report which field is being typed into goes stale the
  // moment the user touches it. Rebuilding the wrapper from the FocusNode's
  // own notifications keeps the flag equal to the real focus state in both
  // directions, and costs nothing when the field is not being edited.
  if (tapFocuses == null) return buildNode();
  return ListenableBuilder(
    listenable: tapFocuses,
    builder: (context, _) => buildNode(),
  );
}

/// Prettify Matrix error codes for end users.
///
/// Two non-obvious decisions are called out inline below so a future
/// pass that wants to "tighten" them cannot do so without seeing the
/// evidence: the wrong-password carve-out for M_FORBIDDEN (so a tester
/// can tell "I typed the password wrong" from "I joined a room I have
/// no power in") and the explicit M_UNRECOGNIZED handling
/// (a tester found `getOwnDisplayName` swallowed the same Matrix
/// error as a generic `Exception`, which crashed the Settings screen on
/// real Android).
String friendlyError(Object e, [L10n? l10n]) {
  final s = e.toString();
  // The core classifies a Matrix failure (ffi_spec.yaml error_kinds, `errcode_kind`
  // in error_kinds.rs); this only turns that kind into text and never reads an
  // errcode or the server's wording. An unclassified error falls through.
  if (e is SessionClosedError) {
    return l10n?.errorSessionChanging ??
        'Not done: the account was being switched or signed out. Try again.';
  }
  if (e is CoreError) {
    switch (e.kind) {
      case CoreErrorKind.wrongPassword:
        return l10n?.loginErrorWrongPassword ?? 'Wrong password — please try again';
      case CoreErrorKind.forbidden:
      case CoreErrorKind.badCredentials:
        return l10n?.loginErrorPermissionDenied ??
            'You don\'t have permission to do that';
      case CoreErrorKind.sessionExpired:
        return l10n?.loginErrorSessionExpired ?? 'Session expired — please sign in again';
      case CoreErrorKind.unrecognized:
        return l10n?.errorUnsupportedByServer ?? 'This server doesn\'t support that yet';
      case CoreErrorKind.notFound:
        return l10n?.errorNotFound ?? 'Not found';
      case CoreErrorKind.limitExceeded:
        return l10n?.errorRateLimited ?? 'Rate limited — slow down';
      case CoreErrorKind.userInUse:
        return l10n?.errorUsernameTaken ?? 'This username is taken';
      case CoreErrorKind.timeout:
        return l10n?.errorRequestTimedOut ?? 'Request timed out';
      case CoreErrorKind.serverError:
        final code = serverErrorStatus(s);
        if (code != null) return l10n?.loginErrorServerStatus(code) ?? 'The server answers $code';
        break;
      case CoreErrorKind.noRootCertificates:
        return l10n?.loginErrorNoRootCertificates ??
            'Cannot check the server: this system has no root certificates';
      case CoreErrorKind.unreachable:
      case CoreErrorKind.discoveredHomeserverFailed:
      case null:
        break;
    }
  }
  if (s.contains('SocketException') || s.contains('HandshakeException')) {
    return l10n?.errorNetwork ?? 'Network error — check your connection';
  }
  if (s.contains('timeout')) {
    return l10n?.errorRequestTimedOut ?? 'Request timed out';
  }
  return s;
}

/// The login screen's version of [friendlyError], and the reason it exists
/// separately.
///
/// A homeserver-discovery timeout reached the banner as the raw exception.
/// Measured, not guessed: the native side bounds discovery with
/// `tokio::time::timeout(20s)` and fails it as `Timed out contacting the
/// homeserver` (native/barechat_core/src/lib.rs), the FFI job wrapper then
/// rethrows `Exception('Discover homeserver failed: <that text>')`, and
/// [friendlyError] matches the substring `timeout` — which "Timed out" does
/// not contain. So every discover timeout fell through to the final `return s`
/// and the banner rendered `Exception: Discover homeserver failed: Timed out
/// contacting the homeserver` in front of a user, in every locale.
///
/// Three properties this function must keep:
///
///   * no raw text reaches the banner — the last arm is a generic localized
///     sentence, so an unmapped backend error can never print itself;
///   * the word "Exception" never reaches the banner — it is an implementation
///     detail of how the FFI layer rethrows, and on this screen it read as
///     though the app had broken;
///   * the raw text still goes somewhere a maintainer can read it, which is
///     what the `debugPrint` below is for. The code goes to the log, not to
///     the UI.
String loginErrorText(L10n l10n, Object e) {
  final s = e.toString();
  final lower = s.toLowerCase();
  // Logged for every failure, localized or not: this is the only place the
  // backend's own wording survives, and a maintainer reading a bug report is
  // the one who needs it.
  debugPrint('barechat: login failed: $s');
  // The core's own classification wins (ffi_spec.yaml error_kinds,
  // `auth_error_kind` in lib.rs). Only an error the core did not classify, or
  // one that never came from the core (a SocketException from Dart itself),
  // reaches the text matching below, which is kept for exactly that case.
  if (e is CoreError) {
    switch (e.kind) {
      case CoreErrorKind.wrongPassword:
        return l10n.loginErrorWrongPassword;
      case CoreErrorKind.badCredentials:
        return l10n.loginErrorBadCredentials;
      case CoreErrorKind.forbidden:
        return l10n.loginErrorUnknown;
      case CoreErrorKind.sessionExpired:
        return l10n.loginErrorSessionExpired;
      case CoreErrorKind.noRootCertificates:
        return l10n.loginErrorNoRootCertificates;
      case CoreErrorKind.unreachable:
        return l10n.loginErrorUnreachable;
      case CoreErrorKind.timeout:
        return l10n.loginErrorTimeout;
      case CoreErrorKind.discoveredHomeserverFailed:
        final p = pointedToFailure(s);
        if (p != null) return l10n.loginErrorPointedToFailed(p.url, p.reason);
        break;
      case CoreErrorKind.serverError:
        final code = serverErrorStatus(s);
        if (code != null) return l10n.loginErrorServerStatus(code);
        break;
      case CoreErrorKind.unrecognized:
      case CoreErrorKind.notFound:
      case CoreErrorKind.limitExceeded:
      case CoreErrorKind.userInUse:
      case null:
        break;
    }
  }
  // Text fallbacks for an error the core did not classify (or that never came
  // from the core), same wording the core's classifier reads.
  final pointed = pointedToFailure(s);
  if (pointed != null) {
    return l10n.loginErrorPointedToFailed(pointed.url, pointed.reason);
  }
  final status = serverErrorStatus(s);
  if (status != null) return l10n.loginErrorServerStatus(status);
  if (lower.contains('m_forbidden')) {
    // Only claim "wrong password" when the message actually says so; a
    // generic M_FORBIDDEN (including the homeserver's "Invalid username or
    // password", which is identical for an unknown user) must not mislead
    // the user into blaming the password.
    final isWrongPassword = lower.contains('wrong password');
    if (isWrongPassword) return l10n.loginErrorWrongPassword;
    // The homeserver's own credential refusals ("Invalid username or
    // password", or the bare "invalid password" some servers send) are the
    // same answer for an unknown user and a wrong password, so the text names
    // both and blames neither alone.
    if (lower.contains('invalid password') ||
        lower.contains('invalid username or password') ||
        lower.contains('invalid credentials')) {
      return l10n.loginErrorBadCredentials;
    }
    return l10n.loginErrorUnknown;
  }
  if (lower.contains('m_unknown_token')) {
    return l10n.loginErrorSessionExpired;
  }
  // "timeout" alone missed this entirely — see the doc comment. "timed out"
  // is what the native bound actually says, and `contains` on the lowered
  // string covers both spellings plus the FFI wrapper's own "timed out".
  // A connect-phase timeout ("Connection timed out", "error trying to
  // connect: ... timed out") means the address never answered at all: it is
  // the unreachable case, not a slow server. Only a timeout that is not
  // about connecting is the "took too long to answer" message.
  final connectPhase = lower.contains('connect') && !lower.contains('contacting');
  if (connectPhase && (lower.contains('timeout') || lower.contains('timed out'))) {
    return l10n.loginErrorUnreachable;
  }
  if (lower.contains('timeout') || lower.contains('timed out')) {
    return l10n.loginErrorTimeout;
  }
  if (lower.contains('socketexception') ||
      lower.contains('handshakeexception') ||
      lower.contains('connection refused') ||
      lower.contains('connect error') ||
      lower.contains('dns error') ||
      lower.contains('network is unreachable') ||
      lower.contains('failed to lookup address')) {
    return l10n.loginErrorUnreachable;
  }
  return l10n.loginErrorUnknown;
}

/// The address and reason out of the core's "The server pointed to `<url>`,
/// which does not answer (`<reason>`)" error (`POINTED_TO_PREFIX` in lib.rs), or
/// null when [message] is not that error.
({String url, String reason})? pointedToFailure(String message) {
  final m = RegExp(r'The server pointed to (\S+), which does not answer \((.*)\)')
      .firstMatch(message);
  return m == null ? null : (url: m.group(1)!, reason: m.group(2)!);
}

/// The HTTP 5xx status in a homeserver error ("the server returned an error:
/// [502] ..."), or null when [message] carries none.
int? serverErrorStatus(String message) {
  final m = RegExp(r'the server returned an error: \[(5\d\d)\]').firstMatch(message);
  return m == null ? null : int.parse(m.group(1)!);
}

/// The core's classification of [e], or null when [e] did not come from the
/// core or the core did not classify it.
CoreErrorKind? coreErrorKindOf(Object e) => e is CoreError ? e.kind : null;

/// Whether the login banner [error] (already localized text) should be followed
/// by the "check the server address" hint.
///
/// A [kind] decides when there is one: only [CoreErrorKind.unreachable] and
/// [CoreErrorKind.timeout] are about the server or the connection; every other
/// kind (credentials, forbidden, expired session, ...) is not, whatever words
/// its sentence happens to contain. With no kind the old text match applies.
bool isServerRelatedLoginError(String error, CoreErrorKind? kind) {
  if (kind != null) {
    return kind == CoreErrorKind.unreachable || kind == CoreErrorKind.timeout;
  }
  final lower = error.toLowerCase();
  return lower.contains('connect') ||
      lower.contains('timeout') ||
      lower.contains('server') ||
      lower.contains('network');
}

/// REQ-CHAT-050: maps a cancelled interactive-verification flow's `reason`
/// (from BareChatBackend.verificationStatus()'s "reason" field, ultimately
/// matrix-sdk-crypto's CancelInfo::reason()) to the specific, human-readable
/// status BareChat shows — "Verification cancelled" for a plain cancel,
/// "Verification failed: `<reason>`" for an actual mismatch/failure — never a
/// blank screen or a raw exception/stack trace.
String verificationCancelMessage(String? reason, [L10n? l10n]) {
  final r = (reason == null || reason.isEmpty)
      ? 'the verification was cancelled'
      : reason;
  return r.toLowerCase().contains('cancelled')
      ? (l10n?.verificationCancelledStatus ?? 'Verification cancelled')
      : (l10n?.verificationFailedReason(r) ?? 'Verification failed: $r');
}

/// Pick an image from gallery and upload via backend. Returns mxc:// URI or null.
Future<String?> pickAndUploadImage(BuildContext context) async {
  // Taken before the picker: what it returns is uploaded by this account.
  final facade = BareChatBackend.screen();
  final picker = ImagePicker();
  final xFile = await picker.pickImage(source: ImageSource.gallery);
  if (xFile == null) return null;
  try {
    final bytes = await xFile.readAsBytes();
    return facade.uploadMedia(
      bytes,
      'image/jpeg',
      filename: xFile.name,
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendlyError(e, L10n.of(context)))),
      );
    }
    return null;
  }
}

Future<FilePickerResult> _withBytes(FilePickerResult result) async =>
    FilePickerResult([
      for (final file in result.files)
        if (file.bytes != null || file.path == null)
          file
        else
          PlatformFile(
            name: file.name,
            size: file.size,
            path: file.path,
            bytes: await File(file.path!).readAsBytes(),
          ),
    ]);

/// The time between picking files and having them ready, which for a large
/// video is many seconds with nothing on screen.
class FilePreparation extends ChangeNotifier {
  /// Shorter waits are not shown, so a quick pick does not flicker.
  static const Duration showAfter = Duration(milliseconds: 300);

  final Set<Completer<void>> _running = {};
  final Set<Completer<void>> _shown = {};
  bool _disposed = false;

  bool get visible => _shown.isNotEmpty;

  /// Android and iOS copy the picked files into the app's cache before the
  /// picking call returns, while the system's own screen covers the app. On the
  /// desktop the call returns paths, and until then the app is in sight behind
  /// the dialog with nothing being prepared yet.
  static bool get pickerCopies =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// [read] applied to what [pick] returns, under this state: from the start of
  /// [pick] where the picker copies, from its return elsewhere. Null when
  /// nothing was picked or [cancel] came first.
  Future<R?> pickThenRead<P, R>(
    Future<P?> Function() pick,
    Future<R?> Function(P picked) read,
  ) async {
    Future<R?> readPicked(P? picked) async =>
        picked == null ? null : await read(picked);
    if (pickerCopies) return run(() async => readPicked(await pick()));
    final picked = await pick();
    return picked == null ? null : run(() => read(picked));
  }

  /// The result of [work], or null when [cancel] came first: what [work]
  /// delivers after that is dropped.
  Future<T?> run<T>(Future<T?> Function() work) async {
    if (_disposed) return null;
    final cancelled = Completer<void>();
    _running.add(cancelled);
    final timer = Timer(showAfter, () {
      _shown.add(cancelled);
      notifyListeners();
    });
    try {
      return await Future.any<T?>([work(), cancelled.future.then((_) => null)]);
    } finally {
      timer.cancel();
      _running.remove(cancelled);
      if (_shown.remove(cancelled) && !_disposed) notifyListeners();
    }
  }

  void cancel() {
    for (final run in _running.toList()) {
      if (!run.isCompleted) run.complete();
    }
    _shown.clear();
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final run in _running.toList()) {
      if (!run.isCompleted) run.complete();
    }
    super.dispose();
  }
}

/// REQ-MEDIA-051: `FilePicker.platform.pickFiles` returns `null` for a
/// genuine user cancel, and — on Linux, per file_picker-10.3.10/lib/src/
/// linux/file_picker_linux.dart's `pickFiles` — for EVERY non-zero
/// xdg-desktop-portal response too, including the portal service being
/// missing/crashed/misconfigured/denied. The plugin has already discarded
/// that distinction by the time either case reaches this app as `null`, so
/// nothing on this side of the boundary can tell them apart from a `null`
/// return alone (see REQ-MEDIA-051). What this app CAN still observe and must react to is the picker
/// call itself throwing (a real cancel/portal-null never throws) — treat
/// that as the "reportable failure" half of this requirement, distinct from
/// the "stay silent" half a plain null result gets.
///
/// Consolidated in one place rather than duplicated per call site
/// (chat_view.dart's `_pickFile`/`_pickGif`, sticker_manager.dart's
/// `_importPack`, login.dart's session-file import all called
/// `FilePicker.platform.pickFiles` directly, each with its own copy of the
/// same `result == null` cancel check and none of them catching a throw) —
/// three-plus near-identical unguarded copies is exactly the shape that let
/// this ship silent in the first place; fixing only one call site would
/// leave the same defect live in the others.
Future<FilePickerResult?> pickFilesOrShowError(
  BuildContext context, {
  String? dialogTitle,
  FileType type = FileType.any,
  List<String>? allowedExtensions,
  bool allowMultiple = false,
  bool withData = false,
  FilePreparation? preparation,
}) async {
  // Where the preparation starts only after the dialog, the bytes are read
  // here, under it, and not inside the picking call. The web has no paths.
  final readAfter =
      withData && preparation != null && !kIsWeb && !FilePreparation.pickerCopies;

  Future<FilePickerResult?> pick() => !kIsWeb && Platform.isLinux
      ? LinuxFilePickerWithParent.pickFiles(
          dialogTitle: dialogTitle,
          type: type,
          allowedExtensions: allowedExtensions,
          allowMultiple: allowMultiple,
          withData: withData && !readAfter,
        )
      : FilePicker.platform.pickFiles(
          // Windows: without an owner the dialog can drop behind the app, and
          // its blocked isolate then keeps the process alive after exit.
          lockParentWindow: true,
          dialogTitle: dialogTitle,
          type: type,
          allowedExtensions: allowedExtensions,
          allowMultiple: allowMultiple,
          withData: withData && !readAfter,
        );
  try {
    if (preparation == null) return await pick();
    return await preparation.pickThenRead(
      pick,
      (result) async => readAfter ? await _withBytes(result) : result,
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${L10n.of(context).chatViewLabelFilePickerFailed}: ${friendlyError(e, L10n.of(context))}',
          ),
        ),
      );
    }
    return null;
  }
}

/// Run [fn] and show a snackbar on error. Returns true on success.
Future<bool> tryOrSnack(Future<void> Function() fn, {String? label}) async {
  // Static version — must be called from a context that has its own error display.
  try {
    await fn();
    return true;
  } catch (e) {
    return false;
  }
}

/// Mixin for StatefulWidget controllers that need error handling.
mixin ErrorHandler<T extends StatefulWidget> on State<T> {
  /// A released session is said in words: the person can repeat the action.
  String _said(Object e) => e is SessionClosedError
      ? friendlyError(e, L10n.of(context))
      : '$e';

  Future<bool> tryOrSnack(Future<void> Function() fn, {String? label}) async {
    try {
      await fn();
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(label != null ? '$label: ${_said(e)}' : _said(e))),
        );
      }
      return false;
    }
  }

  void showError(Object e, {String? label}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(label != null ? '$label: ${_said(e)}' : _said(e))),
    );
  }
}

/// Best-effort MIME type from a file extension (images and videos), else
/// null. Video extensions were added for the unified image+video picker
/// (REQ-FIND-008) so a single multi-select result can be classified into the
/// right msgtype per file — see [msgTypeForMime].
String? mimeTypeFromExtension(String name) {
  final ext = name.split('.').last.toLowerCase();
  switch (ext) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'heic':
      return 'image/heic';
    case 'heif':
      return 'image/heif';
    case 'avif':
      return 'image/avif'; // REQ-CHAT-049 (issue #3114)
    case 'bmp':
      return 'image/bmp';
    case 'mp4':
    case 'm4v':
      return 'video/mp4';
    case 'mov':
      return 'video/quicktime';
    case 'webm':
      return 'video/webm';
    case 'mkv':
      return 'video/x-matroska';
    case 'avi':
      return 'video/x-msvideo';
    case '3gp':
    case '3gpp':
      return 'video/3gpp';
    default:
      return null;
  }
}

/// Matrix msgtype for a mimetype: 'm.video' for any video/*, otherwise
/// 'm.image'. Used to classify each file returned by the unified
/// image+video picker (image_picker's `pickMultipleMedia`, REQ-FIND-008).
String msgTypeForMime(String mimeType) =>
    mimeType.startsWith('video/') ? 'm.video' : 'm.image';

/// Short, display-friendly sender id: `@alice:example.org` → `alice`.
String shortSenderId(String userId) {
  final parts = userId.split(':');
  final local = parts.first;
  return local.startsWith('@') ? local.substring(1) : local;
}

/// Name an avatar takes its initial letter from: the sender's display name
/// when there is one, otherwise the user-id localpart with a leading test
/// prefix (`bc_`) skipped so accounts sharing that prefix do not all get the
/// same letter.
String avatarInitialName(String? displayName, String? userId) {
  final dn = displayName?.trim();
  if (dn != null && dn.isNotEmpty && !dn.startsWith('@')) return dn;
  var local = shortSenderId(dn != null && dn.isNotEmpty ? dn : (userId ?? ''));
  final m = RegExp(r'^b[ce]_').firstMatch(local);
  if (m != null && local.length > m.end) local = local.substring(m.end);
  return local;
}

/// Show a confirm dialog. Returns true when the user confirms.
///
/// Takes caller-supplied label strings with English defaults rather than
/// calling `L10n.of(context)` itself — ~30 call sites' widget tests build a
/// bare `MaterialApp` without `L10n.localizationsDelegates`. Callers with a
/// resolved `L10n` pass localized labels; the call confirmation dialog passes
/// `cancelLabel: l10n.cancel`.
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'OK',
  String? cancelLabel,
  bool destructive = false,
  Widget? note,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: note == null
          ? Text(message)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(message), const SizedBox(height: 8), note],
            ),
      actions: [
        Semantics(
          identifier: DialogIds.cancel,
          child: TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              cancelLabel ??
                  Localizations.of<L10n>(context, L10n)?.cancel ??
                  'Cancel',
            ),
          ),
        ),
        Semantics(
          identifier: DialogIds.confirm,
          child: FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error,
                  )
                : null,
            child: Text(confirmLabel),
          ),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// Masks a sensitive secret for display: a short prefix/suffix stay visible
/// (enough to recognize which credential it is), the middle is replaced with
/// bullets. Used for access tokens and similar credentials shown behind a
/// "reveal" toggle — see [showRevealableSecretDialog].
String maskSecret(String secret, {int prefixLen = 6, int suffixLen = 4}) {
  if (secret.length <= prefixLen + suffixLen + 2) return '•' * secret.length;
  return '${secret.substring(0, prefixLen)}'
      '${'•' * (secret.length - prefixLen - suffixLen)}'
      '${secret.substring(secret.length - suffixLen)}';
}

/// REQ-MISC-009: shows a credential behind a reveal toggle with a copy
/// button — the confirm-then-reveal shape used for the access token in
/// [BCDevicesPage], mirroring how BCBackupPage already reveals the recovery
/// key. Pulled out here (rather than duplicated per page) so it's a single,
/// directly testable piece of UI instead of one more inline dialog builder.
///
/// REQ-L10N (localization sweep, group B): deliberately NOT localized —
/// same reasoning as [confirmDialog]'s doc comment: this is shared
/// infrastructure whose only real call site today (BCDevicesPage) is
/// outside this pass's assigned files, and its own widget test
/// (revealable_secret_test.dart) builds a bare `MaterialApp` with no `L10n`
/// delegate registered.
Future<void> showRevealableSecretDialog(
  BuildContext context, {
  required String title,
  required String secret,
  required String warning,
  String copiedMessage = 'Copied to clipboard',
  String closeId = DialogIds.close,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      var revealed = false;
      return StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                revealed ? secret : maskSecret(secret),
                style: const TextStyle(
                  fontFamily: BCTokens.fontMono,
                  fontSize: BCTokens.sizeBodySmall,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                warning,
                style: TextStyle(
                  fontSize: BCTokens.sizeBodySmall,
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          actions: [
            Semantics(
              identifier: closeId,
              child: TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(L10n.of(ctx).close),
              ),
            ),
            TextButton(
              onPressed: () => setDialogState(() => revealed = !revealed),
              child: Text(
                revealed
                    ? L10n.of(ctx).secretHideAction
                    : L10n.of(ctx).devicesRevealButton,
              ),
            ),
            Semantics(
              identifier: DialogIds.secretCopy,
              child: TextButton(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: secret));
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(copiedMessage)));
                },
                child: Text(L10n.of(context).copy),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// True when two epoch-millis timestamps fall on the same calendar day.
bool isSameDay(int a, int b) {
  final da = DateTime.fromMillisecondsSinceEpoch(a);
  final db = DateTime.fromMillisecondsSinceEpoch(b);
  return da.year == db.year && da.month == db.month && da.day == db.day;
}

/// Short timestamp: HH:MM today, else D/M — used for the chat list's
/// "last activity" preview (chat_list_item.dart).
///
/// REQ-L10N-003/REQ-SMALL-003: [locale], when given, routes both branches
/// through intl's DateFormat (locale-correct month/day order and 12h/24h
/// clock convention) instead of the hardcoded 24h/"D-M" format below. Left
/// optional — rather than always going through DateFormat — so every
/// existing caller/test that doesn't have a locale handy (and
/// test/barechat/utils_test.dart, which pins the literal legacy string)
/// keeps its exact prior behavior; chat_list_item.dart's real render call
/// passes `Localizations.localeOf(context)`.
String formatTimestamp(int ms, [Locale? locale]) {
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final sameDay = isSameDay(ms, now.millisecondsSinceEpoch);
  if (locale == null) {
    if (sameDay) {
      return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    }
    return '${dt.day}/${dt.month}';
  }
  final tag = locale.toString();
  return sameDay
      ? intl.DateFormat.jm(tag).format(dt)
      : intl.DateFormat.Md(tag).format(dt);
}

/// REQ-CHAT-045/REQ-L10N-003/REQ-SMALL-003: "Discord style" timestamp —
/// 'Today at 3:45 PM', 'Yesterday at 3:45 PM', or 'MM/DD/YYYY 3:45 PM' for
/// anything older, gated behind the 'discordTimestamps' setting (see
/// message_bubble.dart's per-message timestamp). A distinct,
/// user-selectable alternative to the app's default relative style ('2m
/// ago', '3h ago'). The "Today"/"Yesterday" wording goes through [l10n]
/// (lib/l10n/intl_en.arb's `todayAt`/`yesterdayAt` keys) instead of
/// hardcoded English literals when available; the time-of-day portion goes
/// through intl's `DateFormat.jm` for [locale], which already picks the
/// locale-appropriate 12h+AM/PM vs. 24h clock convention on its own (no
/// separate AM/PM translation needed) — the same approach
/// message_bubble.dart's `_fullTimestamp` already uses. [l10n] is nullable:
/// the generated `L10n` delegate is deferred-loaded (l10n.yaml's
/// `use-deferred-loading: true`), so callers may not have a resolved
/// instance yet (e.g. a widget's very first frame) — the `??` fallback
/// below is the exact same English literal this function always returned
/// before this pass. The >yesterday numeric fallback intentionally stays a
/// fixed MM/DD/YYYY (unlike `_relativeTime`'s `DateFormat.Md` fallback)
/// since this whole timestamp style is itself a fixed, non-locale-adaptive
/// display preference the user opted into — REQ-CHAT-045 never asked for
/// it to vary by locale.
String discordStyleTimestamp(DateTime dt, L10n? l10n, Locale locale) {
  final now = DateTime.now();
  final time = intl.DateFormat.jm(locale.toString()).format(dt);
  final nowMs = now.millisecondsSinceEpoch;
  final dtMs = dt.millisecondsSinceEpoch;
  if (isSameDay(dtMs, nowMs)) return l10n?.todayAt(time) ?? 'Today at $time';
  final yesterday = now.subtract(const Duration(days: 1));
  if (isSameDay(dtMs, yesterday.millisecondsSinceEpoch)) {
    return l10n?.yesterdayAt(time) ?? 'Yesterday at $time';
  }
  final mm = dt.month.toString().padLeft(2, '0');
  final dd = dt.day.toString().padLeft(2, '0');
  return '$mm/$dd/${dt.year} $time';
}

/// purpose: Give [child] its schema Semantics identifier, merged into the
///   widget's own node so the tap target and the id are one node.
/// input: id: String — a generated `<Screen>Ids` constant; child: Widget.
/// output: Widget — [child] wrapped in MergeSemantics(Semantics(identifier)).
Widget withSemanticsId(String id, Widget child) =>
    mergedControlSemantics(id, Semantics(identifier: id, child: child));

/// purpose: MergeSemantics for one control. In a debug build (every widget
///   test) the merged subtree is checked: with two controls in it only one tap
///   action survives, and the frame reports an error naming [name].
/// input: name: String — the semantics id or a name of the control; child: Widget.
/// output: Widget — MergeSemantics around [child].
/// intent: the only place in lib/ that creates MergeSemantics, so a container
///   with controls of its own cannot be given an id without a red test; such a
///   container takes [withContainerSemanticsId].
Widget mergedControlSemantics(String name, Widget child) {
  assert(() {
    child = _OneControlCheck(name, child: child);
    return true;
  }());
  return MergeSemantics(child: child);
}

// START_ONE_CONTROL_CHECK
// purpose: debug-only render object that counts the controls under a merged node.
// intent: a control is a place with a tap or long-press action; wrappers of one
//   control cover the same rectangle and count once, a nested MergeSemantics
//   declares its own subtree one control.
class _OneControlCheck extends SingleChildRenderObjectWidget {
  const _OneControlCheck(this.name, {required super.child});

  final String name;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOneControlCheck(name);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderOneControlCheck renderObject,
  ) => renderObject.name = name;
}

class _RenderOneControlCheck extends RenderProxyBox {
  _RenderOneControlCheck(this.name);

  String name;
  bool _reported = false;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_reported) return;
    final controls = <Rect>[];
    _collect(this, controls);
    if (controls.length < 2) return;
    _reported = true;
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: FlutterError(
          'Semantics "$name" merges ${controls.length} controls into one node '
          '($controls); use withContainerSemanticsId for a container.',
        ),
        library: 'barechat semantics',
      ),
    );
  }

  void _collect(RenderObject node, List<Rect> controls) {
    if (node is RenderMergeSemantics) {
      final inner = <Rect>[];
      node.visitChildrenForSemantics((child) => _collect(child, inner));
      if (inner.isNotEmpty) _add(controls, inner.first);
      return;
    }
    final config = SemanticsConfiguration();
    node.describeSemanticsConfiguration(config);
    if (node is RenderBox &&
        (config.onTap != null || config.onLongPress != null)) {
      _add(
        controls,
        MatrixUtils.transformRect(node.getTransformTo(this), node.paintBounds),
      );
    }
    node.visitChildrenForSemantics((child) => _collect(child, controls));
  }

  static void _add(List<Rect> controls, Rect rect) {
    if (!controls.contains(rect)) controls.add(rect);
  }
}
// END_ONE_CONTROL_CHECK

/// purpose: Give a container with controls of its own (a card, a dialog, a row
///   with a button) its schema Semantics identifier. [withSemanticsId] would
///   merge the controls into the container's node: one id and one tap action
///   survive, the rest cannot be reached by automation or a screen reader.
/// input: id: String — a generated `<Screen>Ids` constant; child: Widget.
/// output: Widget — [child] under a node of its own whose children stay nodes.
Widget withContainerSemanticsId(String id, Widget child) => Semantics(
  identifier: id,
  container: true,
  explicitChildNodes: true,
  child: child,
);

/// purpose: The app's slider, drawn and handled here instead of by Material's
///   [Slider], because a Material Slider keeps an always-shown OverlayPortal
///   (its value indicator) in the Navigator's Overlay and that overlay child's
///   semantics node is grafted under the Slider's own node. Two measured
///   breakages of the desktop accessibility tree (the UIA tree collapses on
///   Windows and stays so until restart): (1) in the first frame of a pushed
///   page the update carries the overlay node while the page content is not
///   yet in it ("will not be in the tree and is not the new root"); (2) in
///   scrollable content (a video bubble's volume control) the Slider's node is
///   dropped when it leaves the scroll clip and re-added later, but the
///   overlay child stays attached, is not resent, and the engine destroyed it
///   with the Slider's node (LEFT_PENDING / R1 "child is neither in the update
///   nor in the tree"). A Slider inside an Overlay of its own was measured too
///   and breaks the tree differently (the route node gets wrapped when a
///   tooltip shows), so no OverlayPortal is used at all. The slider is one
///   semantics node with the slider flag, the value as a percentage and
///   onIncrease/onDecrease; tap, horizontal drag and the arrow/Home/End keys
///   change the value; while dragging the [label] is drawn above the thumb (in
///   the widget's own paint, not an overlay). Measured with the AxTreeModel
///   (test/barechat/slider_overlay_scroll_semantics_test.dart and
///   test/barechat/tooltip_hover_semantics_sweep_test.dart).
/// input: value in [min, max]; onChanged (null disables); min, max; divisions
///   (snap to that many steps); label (shown while dragging); activeColor,
///   inactiveColor; track height and thumb/overlay radius come from the
///   ambient [SliderTheme] (round shapes only), as the Material Slider did.
/// output: Widget — as wide as the constraints (144 when unbounded), 48 high
///   unless the parent is tighter.
class BCSlider extends StatefulWidget {
  const BCSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.label,
    this.activeColor,
    this.inactiveColor,
  });

  final double value;
  final ValueChanged<double>? onChanged;
  final double min;
  final double max;
  final int? divisions;
  final String? label;
  final Color? activeColor;
  final Color? inactiveColor;

  @override
  State<BCSlider> createState() => _BCSliderState();
}

class _BCSliderState extends State<BCSlider> {
  bool _dragging = false;
  bool _hovering = false;
  bool _focused = false;

  bool get _enabled => widget.onChanged != null;

  double get _span => widget.max - widget.min;

  double get _fraction =>
      _span <= 0 ? 0.0 : ((widget.value - widget.min) / _span).clamp(0.0, 1.0);

  double get _step => widget.divisions != null && widget.divisions! > 0
      ? _span / widget.divisions!
      : _span / 20;

  double _snap(double v) {
    var r = v.clamp(widget.min, widget.max);
    final d = widget.divisions;
    if (d != null && d > 0 && _span > 0) {
      r = widget.min + (((r - widget.min) / _span * d).round() / d) * _span;
    }
    return r;
  }

  void _set(double v) {
    final next = _snap(v);
    if (_enabled && next != widget.value) widget.onChanged!(next);
  }

  void _setFromDx(double dx, double inset, double width) {
    final track = width - 2 * inset;
    if (track <= 0) return;
    _set(widget.min + ((dx - inset) / track).clamp(0.0, 1.0) * _span);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_enabled || event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp) {
      _set(widget.value + _step);
    } else if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowDown) {
      _set(widget.value - _step);
    } else if (key == LogicalKeyboardKey.home) {
      _set(widget.min);
    } else if (key == LogicalKeyboardKey.end) {
      _set(widget.max);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String _percent(double v) =>
      '${(_span <= 0 ? 0.0 : ((v - widget.min) / _span * 100)).round()}%';

  @override
  Widget build(BuildContext context) {
    final theme = SliderTheme.of(context);
    final scheme = Theme.of(context).colorScheme;
    final thumb = theme.thumbShape;
    final overlay = theme.overlayShape;
    final thumbRadius =
        thumb is RoundSliderThumbShape ? thumb.enabledThumbRadius : 10.0;
    final overlayRadius =
        overlay is RoundSliderOverlayShape ? overlay.overlayRadius : 24.0;
    final inset = thumbRadius > overlayRadius ? thumbRadius : overlayRadius;
    final active = _enabled
        ? (widget.activeColor ?? theme.activeTrackColor ?? scheme.primary)
        : scheme.onSurface.withValues(alpha: 0.38);
    final inactive = _enabled
        ? (widget.inactiveColor ??
              theme.inactiveTrackColor ??
              scheme.primary.withValues(alpha: 0.24))
        : scheme.onSurface.withValues(alpha: 0.12);
    final highlighted = _enabled && (_dragging || _hovering || _focused);
    final label = widget.label;
    final textStyle = (Theme.of(context).textTheme.bodyMedium ??
            const TextStyle())
        .copyWith(color: scheme.onPrimary, fontSize: BCTokens.sizeBodySmall);
    final divisions = widget.divisions;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth ? constraints.maxWidth : 144.0;
        return Semantics(
          container: true,
          slider: true,
          enabled: _enabled,
          focusable: _enabled,
          focused: _focused,
          value: _percent(widget.value),
          increasedValue:
              _percent(_snap(widget.value + _step).clamp(widget.min, widget.max)),
          decreasedValue:
              _percent(_snap(widget.value - _step).clamp(widget.min, widget.max)),
          onIncrease: _enabled ? () => _set(widget.value + _step) : null,
          onDecrease: _enabled ? () => _set(widget.value - _step) : null,
          child: ExcludeSemantics(
            child: Focus(
              canRequestFocus: _enabled,
              onFocusChange: (f) => setState(() => _focused = f),
              onKeyEvent: _onKey,
              child: MouseRegion(
                cursor: _enabled
                    ? SystemMouseCursors.click
                    : SystemMouseCursors.basic,
                onEnter: (_) => setState(() => _hovering = true),
                onExit: (_) => setState(() => _hovering = false),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: _enabled
                      ? (d) => _setFromDx(d.localPosition.dx, inset, width)
                      : null,
                  onHorizontalDragStart: _enabled
                      ? (d) {
                          setState(() => _dragging = true);
                          _setFromDx(d.localPosition.dx, inset, width);
                        }
                      : null,
                  onHorizontalDragUpdate: _enabled
                      ? (d) => _setFromDx(d.localPosition.dx, inset, width)
                      : null,
                  onHorizontalDragEnd: _enabled
                      ? (_) => setState(() => _dragging = false)
                      : null,
                  onHorizontalDragCancel: () {
                    if (_dragging) setState(() => _dragging = false);
                  },
                  child: CustomPaint(
                    size: Size(width, 48),
                    painter: _BCSliderPainter(
                      fraction: _fraction,
                      inset: inset,
                      trackHeight: theme.trackHeight ?? 4.0,
                      thumbRadius: thumbRadius,
                      overlayRadius: overlayRadius,
                      active: active,
                      inactive: inactive,
                      highlighted: highlighted,
                      divisions: divisions,
                      label: _dragging && label != null ? label : null,
                      labelColor: scheme.primary,
                      labelStyle: textStyle,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BCSliderPainter extends CustomPainter {
  _BCSliderPainter({
    required this.fraction,
    required this.inset,
    required this.trackHeight,
    required this.thumbRadius,
    required this.overlayRadius,
    required this.active,
    required this.inactive,
    required this.highlighted,
    required this.divisions,
    required this.label,
    required this.labelColor,
    required this.labelStyle,
  });

  final double fraction;
  final double inset;
  final double trackHeight;
  final double thumbRadius;
  final double overlayRadius;
  final Color active;
  final Color inactive;
  final bool highlighted;
  final int? divisions;
  final String? label;
  final Color labelColor;
  final TextStyle labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final left = inset;
    final right = size.width - inset;
    final x = left + (right - left) * fraction;
    final radius = Radius.circular(trackHeight / 2);
    canvas.drawRRect(
      RRect.fromLTRBR(left, cy - trackHeight / 2, right, cy + trackHeight / 2,
          radius),
      Paint()..color = inactive,
    );
    canvas.drawRRect(
      RRect.fromLTRBR(left, cy - trackHeight / 2, x, cy + trackHeight / 2,
          radius),
      Paint()..color = active,
    );
    final d = divisions;
    if (d != null && d > 0 && d <= 100) {
      for (var i = 0; i <= d; i++) {
        final tx = left + (right - left) * i / d;
        canvas.drawCircle(
          Offset(tx, cy),
          trackHeight / 4,
          Paint()..color = tx <= x ? inactive : active,
        );
      }
    }
    if (highlighted) {
      canvas.drawCircle(
        Offset(x, cy),
        overlayRadius,
        Paint()..color = active.withValues(alpha: 0.12),
      );
    }
    canvas.drawCircle(Offset(x, cy), thumbRadius, Paint()..color = active);
    final text = label;
    if (text != null) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      final w = tp.width + 16;
      final h = tp.height + 8;
      final top = cy - thumbRadius - 6 - h;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x - w / 2, top, w, h),
          const Radius.circular(BCTokens.radiusButton),
        ),
        Paint()..color = labelColor,
      );
      tp.paint(canvas, Offset(x - tp.width / 2, top + 4));
    }
  }

  @override
  bool shouldRepaint(_BCSliderPainter old) =>
      fraction != old.fraction ||
      inset != old.inset ||
      trackHeight != old.trackHeight ||
      thumbRadius != old.thumbRadius ||
      overlayRadius != old.overlayRadius ||
      active != old.active ||
      inactive != old.inactive ||
      highlighted != old.highlighted ||
      divisions != old.divisions ||
      label != old.label ||
      labelColor != old.labelColor;
}

/// purpose: Keep the Navigator Overlay's semantics shape constant while a
///   tooltip comes and goes. Without any always-shown overlay child, hovering
///   a Tooltip on a route pushed by go_router makes the Overlay wrap the route's
///   root node in a new node and the next update unwraps it again, re-parenting
///   the route root without sending the old parent (AxTreeModel R2/R4 in
///   test/barechat/tooltip_hover_semantics_sweep_test.dart, "push: chat header
///   -> room settings"). The Material Slider kept such a child by accident; the
///   own slider (BCSlider) no longer does, so this puts one back at a stable,
///   non-scrollable place (a route's shell, never inside scrollable content,
///   where an always-shown overlay child was the UIA-collapse defect itself).
/// input: child: Widget — the route content.
/// output: Widget — [child] next to a 1x1 leaf holding an always-shown, empty
///   OverlayPortal (added one frame after mount, never around [child]).
class BCOverlayAnchor extends StatefulWidget {
  const BCOverlayAnchor({super.key, required this.child});

  final Widget child;

  @override
  State<BCOverlayAnchor> createState() => _BCOverlayAnchorState();
}

class _BCOverlayAnchorState extends State<BCOverlayAnchor> {
  /// False in the frame that mounts the anchor: an overlay child shown in the
  /// frame that creates its route is sent before the route's own nodes and is
  /// left without a parent (AxTreeModel REACH, then R1 on every update).
  bool _armed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _armed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    // The portal sits in a leaf of its own next to [child], never around it:
    // an OverlayPortal flags its child as a traversal parent, and around the
    // whole route that flag would merge into the same node as the flag of
    // every Tooltip below it, of which only the first survives (see
    // withTooltipBoundary).
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        if (_armed) const _BCOverlayAnchorLeaf(),
      ],
    );
  }
}

class _BCOverlayAnchorLeaf extends StatefulWidget {
  const _BCOverlayAnchorLeaf();

  @override
  State<_BCOverlayAnchorLeaf> createState() => _BCOverlayAnchorLeafState();
}

class _BCOverlayAnchorLeafState extends State<_BCOverlayAnchorLeaf> {
  final OverlayPortalController _controller = OverlayPortalController(
    debugLabel: 'BCOverlayAnchor',
  )..show();

  @override
  Widget build(BuildContext context) => Positioned(
    left: 0,
    top: 0,
    width: 1,
    height: 1,
    child: Semantics(
      container: true,
      child: OverlayPortal(
        controller: _controller,
        overlayChildBuilder: (context) =>
            Semantics(container: true, child: const SizedBox.shrink()),
        child: const SizedBox.shrink(),
      ),
    ),
  );
}

/// purpose: Give a Tooltip (or an IconButton with `tooltip:`) its own
///   semantics node, so it is not merged into a sibling's or parent's node.
///   Every Tooltip is an OverlayPortal whose child is flagged as a traversal
///   parent; when two of them merge into one node only the first flag
///   survives, and hovering the other sends its overlay node with no parent
///   listing it, an update the desktop accessibility tree rejects (UIA tree
///   collapses on Windows). Same cause and fix as the room settings
///   name/topic form (RoomNameTopicForm: Semantics(container: true)).
/// input: child: Widget — the Tooltip, or the control that builds one.
/// output: Widget — [child] under its own container node.
Widget withTooltipBoundary(Widget child) =>
    Semantics(container: true, child: child);

/// purpose: Keep the hover tooltip of an IconButton that sits under
///   `Semantics(excludeSemantics: true)` (or a MergeSemantics) from orphaning its
///   overlay node. The IconButton's own Tooltip is an OverlayPortal whose child
///   node is flagged as a traversal parent; excluded or merged away, that node is
///   not in the tree, so on hover the overlay's node is sent with no parent
///   listing it, an update the desktop accessibility tree rejects (UIA tree
///   collapses on Windows; see the room settings name/topic comment). The tooltip
///   is hoisted OUTSIDE the excluding node into its own container node, and the
///   inner one is switched off; the wrapped node keeps its id, label and action.
/// input: message: String — the same text the control's own `tooltip:` carries;
///   child: Widget — the `Semantics(excludeSemantics: true, child: IconButton)`.
/// output: Widget — child under a container node, Tooltip and TooltipVisibility.
Widget withHoverTooltip(String message, Widget child) => Semantics(
  container: true,
  child: Tooltip(
    message: message,
    excludeFromSemantics: true,
    child: TooltipVisibility(visible: false, child: child),
  ),
);

/// purpose: [withSemanticsId] for a tooltip-bearing control (a PopupMenuButton
///   or IconButton given `tooltip:`) without orphaning semantics nodes. The
///   control's own Tooltip is an OverlayPortal whose child node is flagged as a
///   traversal parent; inside a MergeSemantics that node is merged away, yet the
///   framework still sends it in the update, with no parent listing it. The
///   engine's AXTree then rejects the update (an "id will not be in the tree and
///   is not the new root") and, on Windows, keeps a stale tree for good. So the
///   hover tooltip is hoisted OUTSIDE the merge and the inner one is switched
///   off; the merged node keeps the id, the label and the tap action.
/// input: id: String — a `<Screen>Ids` constant; tooltip: String — the same text
///   the control's own `tooltip:` carries; child: Widget — the control.
/// output: Widget — the control under Tooltip, MergeSemantics and Semantics(identifier).
Widget withSemanticsIdAndTooltip(String id, String tooltip, Widget child) =>
    Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: mergedControlSemantics(
        id,
        Semantics(
          identifier: id,
          tooltip: tooltip,
          child: TooltipVisibility(visible: false, child: child),
        ),
      ),
    );
