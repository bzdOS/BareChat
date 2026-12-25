// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BC_ICON
// purpose: Draw an icon of the design (BCIcons) the way [Icon] draws a font
//   icon: size and colour from the arguments or the surrounding IconTheme.
// contract: decorative — it adds no semantics node; the control around it
//   carries the name.
// END_BC_ICON
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:flutter/material.dart';

class BCIcon extends StatelessWidget {
  final BCGlyph glyph;
  final double? size;
  final Color? color;

  const BCIcon(this.glyph, {super.key, this.size, this.color});

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final side = size ?? theme.size ?? BCIcons.grid;
    return SizedBox.square(
      dimension: side,
      child: CustomPaint(
        painter: _GlyphPainter(
          glyph,
          color ?? theme.color ?? Theme.of(context).colorScheme.onSurface,
        ),
      ),
    );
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
