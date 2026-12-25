// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_FOOTER_COLUMN

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The body of a bubble with its footer (time and marks) at the end edge.
///
/// The column is as wide as the wider of the two, so the footer reaches the
/// bubble's end edge without stretching the bubble to its maximum width, which
/// an Align inside a Column would do.
class FooterColumn extends MultiChildRenderObjectWidget {
  FooterColumn({super.key, required Widget body, Widget? footer})
    : super(children: [body, ?footer]);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFooterColumn(Directionality.of(context));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderFooterColumn).textDirection = Directionality.of(
      context,
    );
  }
}

class _Data extends ContainerBoxParentData<RenderBox> {}

class _RenderFooterColumn extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _Data>,
        RenderBoxContainerDefaultsMixin<RenderBox, _Data> {
  _RenderFooterColumn(this._textDirection);

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  RenderBox get _body => firstChild!;
  RenderBox? get _footer => childAfter(_body);

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _Data) child.parentData = _Data();
  }

  Size _size(BoxConstraints constraints, ChildLayouter layout) {
    final inner = BoxConstraints(maxWidth: constraints.maxWidth);
    final body = layout(_body, inner);
    final footer = _footer == null ? Size.zero : layout(_footer!, inner);
    return constraints.constrain(
      Size(math.max(body.width, footer.width), body.height + footer.height),
    );
  }

  @override
  void performLayout() {
    size = _size(constraints, ChildLayoutHelper.layoutChild);
    final ltr = _textDirection == TextDirection.ltr;
    (_body.parentData! as _Data).offset = Offset(
      ltr ? 0 : size.width - _body.size.width,
      0,
    );
    final footer = _footer;
    if (footer != null) {
      (footer.parentData! as _Data).offset = Offset(
        ltr ? size.width - footer.size.width : 0,
        _body.size.height,
      );
    }
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _size(constraints, ChildLayoutHelper.dryLayoutChild);

  double _widest(double Function(RenderBox) of) =>
      math.max(of(_body), _footer == null ? 0 : of(_footer!));

  double _sum(double Function(RenderBox) of) =>
      of(_body) + (_footer == null ? 0 : of(_footer!));

  @override
  double computeMinIntrinsicWidth(double height) =>
      _widest((c) => c.getMinIntrinsicWidth(height));

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _widest((c) => c.getMaxIntrinsicWidth(height));

  @override
  double computeMinIntrinsicHeight(double width) =>
      _sum((c) => c.getMinIntrinsicHeight(width));

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _sum((c) => c.getMaxIntrinsicHeight(width));

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}
