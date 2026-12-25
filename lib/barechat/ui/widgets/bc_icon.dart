// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BC_ICON
// purpose: Draw an icon of the design (BCIcons) the way [Icon] draws a font
//   icon: size and colour from the arguments or the surrounding IconTheme.
// contract: decorative unless given a [BCIcon.semanticLabel], as [Icon] is;
//   otherwise the control around it carries the name.
// END_BC_ICON
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:flutter/material.dart';

class BCIcon extends StatelessWidget {
  final BCGlyph glyph;
  final double? size;
  final Color? color;

  /// What a screen reader says for it; null adds no semantics node.
  final String? semanticLabel;

  const BCIcon(
    this.glyph, {
    super.key,
    this.size,
    this.color,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final side = size ?? theme.size ?? BCIcons.grid;
    var paint = color ?? theme.color ?? Theme.of(context).colorScheme.onSurface;
    final opacity = theme.opacity ?? 1;
    if (opacity != 1) paint = paint.withValues(alpha: paint.a * opacity);
    Widget drawn = CustomPaint(painter: _GlyphPainter(glyph, paint));
    if (glyph.mirrored && Directionality.maybeOf(context) == TextDirection.rtl) {
      drawn = Transform.flip(flipX: true, transformHitTests: false, child: drawn);
    }
    // like [Icon]: a parent that forces a larger box (a field's prefix) does not
    // stretch the drawing, it stays [side] in the middle
    final picture = SizedBox.square(
      dimension: side,
      child: Center(child: SizedBox.square(dimension: side, child: drawn)),
    );
    return semanticLabel == null
        ? picture
        : Semantics(label: semanticLabel, child: picture);
  }
}

class _GlyphPainter extends CustomPainter {
  final BCGlyph glyph;
  final Color color;

  const _GlyphPainter(this.glyph, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / BCIcons.grid, size.height / BCIcons.grid);
    canvas.drawPath(
      glyph.stroke(),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = BCIcons.strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    final solid = glyph.fill;
    if (solid != null) canvas.drawPath(solid(), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.glyph != glyph || old.color != color;
}
