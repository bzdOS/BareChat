// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_TEXT_WIDGETS

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).

class CodeBlock extends StatelessWidget {
  final Widget child;
  final String copyText;
  final String? language;
  const CodeBlock({super.key, 
    required this.child,
    required this.copyText,
    this.language,
  });

  void _copy(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    Clipboard.setData(ClipboardData(text: copyText));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(l10n?.chatViewCodeCopiedMessage ?? 'Code copied'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: BCTokens.space10, vertical: BCTokens.space6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (language != null && language!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: BCTokens.space4),
              child: Align(
                alignment: Alignment.centerRight,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: BCTokens.space6,
                    vertical: BCTokens.space2,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    language!,
                    style: TextStyle(
                      fontSize: BCTokens.sizeChip,
                      fontFamily: BCTokens.fontMono,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          // REQ-MISC-004 (FC #922): a plain, unwrapped `child` here always
          // soft-wrapped or clipped a long code line instead of letting it
          // scroll — a horizontal `SingleChildScrollView` gives the child an
          // unbounded width constraint along the scroll axis, so text/code
          // widgets inside it naturally render each explicit line (still
          // split on real "\n"s, so multi-line code layout/preview-line
          // truncation is untouched) without soft-wrapping it, and any line
          // wider than the bubble simply scrolls instead of wrapping or
          // being clipped.
          SingleChildScrollView(scrollDirection: Axis.horizontal, child: child),
          Align(
            alignment: Alignment.centerRight,
            child: Tooltip(
              message: language != null && language!.isNotEmpty
                  ? (maybeL10n(context)?.messageCopyCodeBlockLanguageTooltip(language!) ?? 'Copy the $language code block')
                  : (maybeL10n(context)?.messageCopyCodeBlockTooltip ?? 'Copy the code block'),
              child: TextButton.icon(
                onPressed: () => _copy(context),
                icon: const BCIcon(BCIcons.copy, size: 14),
                label: Text(l10n?.chatViewCopyCodeAction ?? 'Copy code'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: BCTokens.space8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: theme.colorScheme.primary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Collapsible plain-text body: renders up to [maxLines] with an ellipsis and,
/// when truncated, a "Show more"/"Show less" toggle that expands to full text.
class ExpandableText extends StatefulWidget {
  final String text;
  final int maxLines;
  final TextStyle style;
  final TextDirection? textDirection;

  const ExpandableText({super.key, 
    required this.text,
    required this.maxLines,
    required this.style,
    this.textDirection,
  });

  @override
  State<ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<ExpandableText>
    with AutomaticKeepAliveClientMixin<ExpandableText> {
  bool _expanded = false;

  // REQ-CHAT-048 ("open a chat with expanded details... scroll and confirm
  // the element stays expanded"): without this, an expanded long message's
  // `_expanded` flag lived only in this State object, which the enclosing
  // timeline ListView.builder disposes once the bubble scrolls far enough
  // off-screen — scrolling back created a brand-new State with `_expanded`
  // back to its `false` default, silently re-collapsing a message the user
  // had deliberately expanded. Only keeps the (comparatively rare) expanded
  // bubbles alive off-screen, not every message in the timeline.
  @override
  bool get wantKeepAlive => _expanded;

  @override
  Widget build(BuildContext context) {
    super.build(context); // required by AutomaticKeepAliveClientMixin
    final maxLines = widget.maxLines;
    final style = widget.style;
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: maxLines,
          textDirection: widget.textDirection ?? Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final isTruncated = painter.didExceedMaxLines;
        painter.dispose();
        // How many lines the ellipsis is hiding, measured from an actual full
        // layout of the text. Only measured when the message is truncated, so
        // the common short-message case pays no extra layout cost.
        var hiddenLines = 0;
        if (isTruncated) {
          final full = TextPainter(
            text: TextSpan(text: widget.text, style: style),
            textDirection: widget.textDirection ?? Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout(maxWidth: constraints.maxWidth);
          final totalLines = full.computeLineMetrics().length;
          hiddenLines = totalLines > maxLines ? totalLines - maxLines : 0;
          full.dispose();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.text,
              maxLines: _expanded ? null : maxLines,
              overflow: TextOverflow.ellipsis,
              textDirection: widget.textDirection,
              style: style,
            ),
            if (isTruncated || _expanded)
              Tooltip(
                message: _expanded
                    ? (maybeL10n(context)?.messageCollapseTooltip ?? 'Tap to collapse message')
                    : hiddenLines > 0
                    ? (maybeL10n(context)?.messageExpandHiddenLinesTooltip(hiddenLines) ?? 'Tap to expand full message — $hiddenLines more ${hiddenLines == 1 ? 'line' : 'lines'} hidden')
                    : (maybeL10n(context)?.messageExpandTooltip ?? 'Tap to expand full message'),
                child: TextButton(
                  onPressed: () => setState(() {
                    _expanded = !_expanded;
                    // Tells AutomaticKeepAliveClientMixin that
                    // wantKeepAlive's value may just have changed.
                    updateKeepAlive();
                  }),
                  style: TextButton.styleFrom(
                    foregroundColor: style.color,
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    _expanded
                        ? Localizations.of<L10n>(context, L10n)?.showLess ??
                              'Show less'
                        : Localizations.of<L10n>(context, L10n)?.showMore ??
                              'Show more',
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// purpose: Code-block body inside a message bubble: subtle surfaceVariant
/// background for clarity with a small "Copy code" button beneath it.
/// REQ-CHAT-036: one `||spoiler||` segment inside a message body — hidden
/// (black-on-black, matching [parseSpoilers]'s existing mask) until
/// tapped, then reveals in place; tapping again re-hides it. Deliberately
/// its own tiny widget (rather than mutable state threaded through
/// [BCMessageBubble], which is a [StatelessWidget]) so each spoiler in a
/// message — and each spoiler across different messages — toggles
/// independently, and naturally resets to hidden if the bubble scrolls far
/// enough to be disposed and rebuilt later (no explicit reset needed).
class SpoilerReveal extends StatefulWidget {
  final String text;
  final TextStyle style;
  const SpoilerReveal({super.key, required this.text, required this.style});

  @override
  State<SpoilerReveal> createState() => _SpoilerRevealState();
}

class _SpoilerRevealState extends State<SpoilerReveal> {
  bool _revealed = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/touch
    // only, invisible to keyboard focus traversal despite being the only
    // way to reveal a spoiler. Material + InkWell is focusable and
    // Enter/Space-activatable by default. The label is also a small,
    // in-scope accessibility improvement beyond the keyboard-focus fix
    // itself: a bare GestureDetector's default semantics always exposed
    // the real spoiler [Text] as its label regardless of the visual
    // black-on-black mask (Flutter's Text semantics ignore foreground
    // color), leaking the hidden content to screen readers before it was
    // ever revealed — the explicit label here tracks [_revealed] instead,
    // and the real Text is excluded from semantics so it can't leak
    // through underneath it.
    return Semantics(
      button: true,
      label: _revealed ? widget.text : (maybeL10n(context)?.messageSpoilerHidden ?? 'Hidden spoiler — tap to reveal'),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => setState(() => _revealed = !_revealed),
          onFocusChange: (f) => setState(() => _focused = f),
          // The ink focus highlight paints under the opaque spoiler bar and
          // is invisible there, so focus draws an accent outline on top.
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: _focused
                  ? Border.all(color: BCPalette.of(context).acc, width: 2)
                  : null,
            ),
            child: ExcludeSemantics(
              child: Text(
                widget.text,
                style: _revealed
                    ? widget.style
                    : widget.style.copyWith(
                        // Fixed on purpose: an opaque black bar hides the
                        // spoiler text in every theme.
                        backgroundColor: BCTokens.light.shadow,
                        color: BCTokens.light.transparent,
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
