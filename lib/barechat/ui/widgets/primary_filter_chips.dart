// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_PRIMARY_FILTER_CHIPS
// purpose: The filter chips that stay on the chat list's one-line filter row.
// intent: A chip's text is never scaled: where the row is too narrow for a long
//   word the chip gives up padding and icon, then the word itself.
// contract: BCPrimaryFilterChips(chips, trailing) shows every chip and then
//   [trailing] on one line; a chip without its word keeps the word as its
//   tooltip and its screen-reader name.
// END_PRIMARY_FILTER_CHIPS
import 'dart:math' as math;

import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:flutter/material.dart';

/// What one filter chip says.
class BCFilterChipData {
  final BCGlyph icon;
  final String text;

  /// What is left of [text] when there is no room for the word; empty leaves
  /// the icon alone.
  final String short;
  final String? tooltip;
  final bool selected;
  final VoidCallback onSelect;

  const BCFilterChipData({
    required this.icon,
    required this.text,
    this.short = '',
    this.tooltip,
    required this.selected,
    required this.onSelect,
  });
}

/// How much a chip shows, from the widest to the narrowest.
enum _Shape { iconAndText, text, iconAndShort }

class BCPrimaryFilterChips extends StatelessWidget {
  final List<BCFilterChipData> chips;
  final Widget trailing;
  final double trailingWidth;

  const BCPrimaryFilterChips({
    super.key,
    required this.chips,
    required this.trailing,
    this.trailingWidth = 48,
  });

  static const double _gap = BCTokens.space6;
  static const double _iconSize = 16;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final shapes = _fit(context, box.maxWidth - trailingWidth);
        return Row(
          children: [
            for (var i = 0; i < chips.length; i++)
              // the flex is the chip's own width: every chip gets at least
              // that, and an estimate a pixel short cannot overflow the row
              Flexible(
                flex: (_width(context, chips[i], shapes[i]) + _gap).ceil(),
                child: Padding(
                  padding: const EdgeInsets.only(right: _gap),
                  child: _chip(chips[i], shapes[i]),
                ),
              ),
            SizedBox(width: trailingWidth, height: 48, child: trailing),
          ],
        );
      },
    );
  }

  /// The widest shapes that fit [room]: all chips whole, then all without
  /// icons, then the longest ones cut to their icon, one at a time.
  List<_Shape> _fit(BuildContext context, double room) {
    bool fits(List<_Shape> shapes) {
      var sum = 0.0;
      for (var i = 0; i < chips.length; i++) {
        sum += _width(context, chips[i], shapes[i]).ceil() + _gap;
      }
      return sum <= room;
    }

    for (final shape in const [_Shape.iconAndText, _Shape.text]) {
      final all = List.filled(chips.length, shape);
      if (fits(all)) return all;
    }
    final shapes = List.filled(chips.length, _Shape.text);
    final longestFirst = [for (var i = 0; i < chips.length; i++) i]
      ..sort((a, b) => chips[b].text.length.compareTo(chips[a].text.length));
    for (final i in longestFirst) {
      shapes[i] = _Shape.iconAndShort;
      if (fits(shapes)) break;
    }
    return shapes;
  }

  double _width(BuildContext context, BCFilterChipData chip, _Shape shape) {
    final theme = Theme.of(context);
    final word = shape == _Shape.iconAndShort ? chip.short : chip.text;
    final painter = TextPainter(
      text: TextSpan(
        text: word,
        style: theme.textTheme.labelLarge?.merge(theme.chipTheme.labelStyle),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final textWidth = word.isEmpty ? 0.0 : painter.width;
    final textHeight = painter.height;
    painter.dispose();
    final padding = 2 * _padding(shape);
    final label = word.isEmpty ? 0.0 : textWidth + 2 * _labelPadding(shape);
    final avatar = shape == _Shape.text ? 0.0 : math.max(_iconSize, textHeight);
    return math.max(kMinInteractiveDimension, padding + avatar + label);
  }

  static double _padding(_Shape shape) =>
      shape == _Shape.iconAndText ? BCTokens.space8 : BCTokens.space4;

  static double _labelPadding(_Shape shape) =>
      shape == _Shape.iconAndText ? BCTokens.space8 : BCTokens.space4;

  Widget _chip(BCFilterChipData data, _Shape shape) {
    final cut = shape == _Shape.iconAndShort;
    final chip = SizedBox(
      height: 48,
      child: FilterChip(
        label: !cut
            ? Text(data.text)
            : data.short.isEmpty
            ? Semantics(label: data.text, child: const SizedBox.shrink())
            : Text(data.short, semanticsLabel: data.text),
        avatar: shape == _Shape.text
            ? null
            : BCIcon(data.icon, size: _iconSize),
        padding: EdgeInsets.symmetric(
          horizontal: _padding(shape),
          vertical: BCTokens.space8,
        ),
        labelPadding: EdgeInsets.symmetric(
          horizontal: cut && data.short.isEmpty ? 0 : _labelPadding(shape),
        ),
        selected: data.selected,
        // a chosen chip is marked by its colour; a tick would widen it
        showCheckmark: false,
        onSelected: (_) => data.onSelect(),
        visualDensity: VisualDensity.standard,
        materialTapTargetSize: MaterialTapTargetSize.padded,
      ),
    );
    final tooltip = !cut ? data.tooltip : [data.text, ?data.tooltip].join('. ');
    return tooltip == null ? chip : Tooltip(message: tooltip, child: chip);
  }
}
