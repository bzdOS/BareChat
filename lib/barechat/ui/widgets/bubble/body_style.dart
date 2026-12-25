// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_BODY_STYLE

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_widgets.dart';

/// Extract the language from a `<pre><code class="language-...">` block in
/// the formatted body, or null when no known language is annotated.
String? _codeLanguage(String formattedBody) {
  final match = RegExp(
    "<code[^>]*\\bclass=[\"']language-([A-Za-z0-9_+-]+)",
  ).firstMatch(formattedBody);
  final lang = match?.group(1);
  if (lang == null || lang.isEmpty) return null;
  return lang;
}

/// Global font size for messages (set via App Settings), read live from
/// AppState on every use (default 14.5 — see requirements/settings.xml's
/// `fontSize` setting). REQ-PLAT-037: this used to be a static field
/// (`static double fontSize = 14.5;`) that only ever changed via a
/// `refreshFontSize()` method with zero call sites anywhere in lib/ — so
/// message-bubble text was permanently frozen at the 14.5 default and
/// never actually reflected a user's font-size slider change, not even
/// after an app restart, while the context menu's "Font: N px" label
/// ([fontSizeLabel] below) *did* read AppState live and would show the
/// new size — a real, user-visible inconsistency. Now reads live, exactly
/// like [fontSizeLabel] and every other per-build AppState().doubleOf/
/// boolOf read in this file (e.g. `bubbleRadius` above).
double get fontSize => AppState().doubleOf(SettingKeys.fontSize);

/// '14' or '14.5' — the current message font size for the 'Font: N px'
/// label in the context menu, read live from AppState (default 14).
String fontSizeLabel() {
  final v = AppState().doubleOf(SettingKeys.fontSize);
  final size = v > 0 ? v : 14.0;
  return size == size.roundToDouble()
      ? size.round().toString()
      : size.toStringAsFixed(1);
}

/// Inclusive Unicode ranges that count as emoji for the large-emoji
/// rendering: pictographs, dingbats, misc symbols, arrows, keycaps and
/// regional indicators, plus © ® ™ ℹ.
final List<(int, int)> _emojiRanges = [
  (0x00A9, 0x00AE),
  (0x203C, 0x2049),
  (0x2122, 0x2139),
  (0x2194, 0x21FF),
  (0x2300, 0x23FF),
  (0x24C2, 0x24C2),
  (0x25AA, 0x25AB),
  (0x25B6, 0x25C0),
  (0x25FB, 0x25FE),
  (0x2600, 0x27BF),
  (0x2934, 0x2935),
  (0x2B00, 0x2BFF),
  (0x3030, 0x303D),
  (0x3297, 0x3299),
  (0x1F000, 0x1FAFF),
];

/// True when [text] is made up of only emoji (whitespace stripped), e.g.
/// '👍', '❤️', '🇩🇪', or '😀 👍'. Falls back to false on empty text.
bool isOnlyEmoji(String text) {
  final compact = text.trim().replaceAll(RegExp(r'\s'), '');
  if (compact.isEmpty) return false;
  return compact.runes.every(_isEmojiCodePoint);
}

/// True when a single Unicode code point is emoji or an emoji modifier
/// (zero-width joiner, combining keycap, variation selector).
bool _isEmojiCodePoint(int r) {
  for (final (lo, hi) in _emojiRanges) {
    if (r >= lo && r <= hi) return true;
  }
  return r == 0x200D || r == 0x20E3 || (r >= 0xFE00 && r <= 0xFE0F);
}

/// Copy a permalink to the quoted message and confirm via SnackBar.
bool get isDesktop =>
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux ||
    defaultTargetPlatform == TargetPlatform.macOS;

extension BubbleBodyStyle on BCMessageBubbleInputs {
  /// True when the message body carries a code block: markdown fences (```)
  /// or HTML <code>/<pre> in the formatted body.
  bool get _hasCodeBlock {
    final displayText =
        event.formattedBody != null && event.formattedBody!.isNotEmpty
        ? stripHtml(event.formattedBody!)
        : (event.body ?? '');
    final formattedBody = event.formattedBody ?? '';
    return displayText.contains('```') ||
        formattedBody.contains('<code>') ||
        formattedBody.contains('<pre>');
  }

  /// Wrap a code-block body in a subtle background container with a
  /// "Copy code" button beneath it; non-code bodies pass through unchanged.
  Widget codeBody(Widget child) {
    if (!_hasCodeBlock) return child;
    return CodeBlock(
      copyText: event.body ?? '',
      language: _codeLanguage(event.formattedBody ?? ''),
      child: child,
    );
  }

  /// Wrap [child] in an explanatory Tooltip when [onlyEmoji] is true, so the
  /// large-emoji body also conveys its nature on hover/long-press.
  Widget emojiOnlyTooltip(bool onlyEmoji, L10n? l10n, Widget child) {
    if (!onlyEmoji) return child;
    return Tooltip(
      message: l10n?.chatViewEmojiOnlyMessageTooltip ?? 'Emoji-only message',
      child: child,
    );
  }

  /// Localized 'N words · M characters' for a plain-text body, or null when
  /// the body is empty, emoji-only, a code block, or media. Used by
  /// [bodyStatsHint]. Long bodies (>= 100 words) get a '~N min read'
  /// estimate at the standard 200 words/minute.
  String? _bodyStats(L10n? l10n) {
    final body = event.body;
    if (body == null || body.trim().isEmpty) return null;
    if (_hasCodeBlock ||
        isOnlyEmoji(body) ||
        const {
          'm.image',
          'm.file',
          'm.audio',
          'm.video',
          'm.location',
          'm.sticker',
        }.contains(event.messageType)) {
      return null;
    }
    final words = body
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .length;
    final chars = body.runes.length;
    if (l10n == null) {
      final readText = words >= 100
          ? ' · ~${(words / 200).ceil()} min read'
          : '';
      return '$words ${words == 1 ? 'word' : 'words'} · '
          '$chars ${chars == 1 ? 'character' : 'characters'}$readText';
    }
    return words >= 100
        ? l10n.chatViewBodyStatsReadHint(words, chars, (words / 200).ceil())
        : l10n.chatViewBodyStatsHint(words, chars);
  }

  /// Expose the word/character count to screen readers only. It is not a
  /// hover Tooltip: a Tooltip over the body covered the bubble under a
  /// resting mouse.
  Widget bodyStatsHint(L10n? l10n, Widget child) {
    final stats = _bodyStats(l10n);
    if (stats == null) return child;
    return Semantics(hint: stats, child: child);
  }

  /// Base style for the message body. Emoji-only messages render much
  /// larger (like a sticker) instead of at the normal text size.
  TextStyle bodyStyle(ThemeData theme, String text) {
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface;
    if (isOnlyEmoji(text)) {
      return TextStyle(fontSize: 28, height: 1.2, color: color);
    }
    return TextStyle(fontSize: fontSize, height: 1.35, color: color);
  }

  /// The body style of a RichText body, which inherits no text style of its
  /// own: the app's text family at the message font size.
  TextStyle richBodyStyle(ThemeData theme) => TextStyle(
    fontFamily: BCTokens.fontText,
    fontSize: fontSize,
    height: 1.35,
    color: outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface,
  );

  Widget constrainedBubble({required Widget child}) {
    if (isImage) return child;
    final isTextLike =
        event.messageType == 'm.text' ||
        event.messageType == 'm.emote' ||
        event.messageType == null;
    if (!isTextLike) return child;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: child,
    );
  }
}
