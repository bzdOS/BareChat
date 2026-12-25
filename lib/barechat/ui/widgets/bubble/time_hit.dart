// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_TIME_HIT

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).

/// Marks a footer tap box (the time, the edited tag) so [TimeHitSurface] can find it.
class TimeHitAnchor extends SingleChildRenderObjectWidget {
  const TimeHitAnchor({super.key, required Widget child}) : super(child: child);
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderTimeAnchor();
}

class _RenderTimeAnchor extends RenderProxyBox {}

/// REQ-THEME-037: the time's tap box is 48x48 but is laid out at the time
/// line's own height (no empty band in the bubble). Parents reject hits
/// outside their layout bounds, so the real tap area is restored here, at the
/// bubble surface: a hit that lands on nothing else inside the surface but
/// within the anchor's 48dp box is forwarded to the time's handler.
class TimeHitSurface extends SingleChildRenderObjectWidget {
  const TimeHitSurface({super.key, required Widget child}) : super(child: child);
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTimeHitSurface();
}

class _RenderTimeHitSurface extends RenderProxyBox {
  /// The anchor whose 48dp box holds [position], the nearest one if several.
  _RenderTimeAnchor? _anchorAt(Offset position) {
    _RenderTimeAnchor? best;
    var distance = double.infinity;
    void visit(RenderObject o) {
      if (o is _RenderTimeAnchor) {
        if (o.hasSize && o.attached && _areaOf(o).contains(position)) {
          final d = (_areaOf(o).center - position).distanceSquared;
          if (d < distance) {
            best = o;
            distance = d;
          }
        }
        return;
      }
      o.visitChildren(visit);
    }

    visitChildren(visit);
    return best;
  }

  Rect _areaOf(_RenderTimeAnchor anchor) {
    final box = MatrixUtils.transformRect(
      anchor.getTransformTo(this),
      Offset.zero & anchor.size,
    );
    return Rect.fromCenter(
      center: box.center,
      width: box.width < 48 ? 48 : box.width,
      height: box.height < 48 ? 48 : box.height,
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final anchor = _anchorAt(position);
    if (anchor == null) {
      return super.hitTest(result, position: position);
    }
    final toThis = anchor.getTransformTo(this);
    // Probe first: when the time's own (layout-sized) box is already hit,
    // nothing to add, and adding it twice would register its recognizers twice.
    final probe = BoxHitTestResult();
    super.hitTest(probe, position: position);
    for (final e in probe.path) {
      final t = e.target;
      if (t is RenderObject && _isWithin(t, anchor)) {
        return super.hitTest(result, position: position);
      }
    }
    // Something else with its own tap handling sits here (thread row,
    // reaction chip, link...): that wins, the time's box only fills the rest.
    // The bubble's own SelectionArea listener is the topmost one under this
    // box and is not counted.
    var listeners = 0;
    for (final e in probe.path) {
      final t = e.target;
      if (t is RenderPointerListener && _isWithin(t, this) && !identical(t, this)) {
        listeners++;
      }
    }
    void addAnchor() => result.addWithPaintTransform(
      transform: toThis,
      position: position,
      hitTest: (BoxHitTestResult r, Offset _) =>
          anchor.hitTest(r, position: anchor.size.center(Offset.zero)),
    );
    if (listeners > 1) {
      super.hitTest(result, position: position);
      addAnchor();
    } else {
      // Added first, so the time's tap wins the gesture arena inside its box.
      addAnchor();
      super.hitTest(result, position: position);
    }
    return true;
  }

  static bool _isWithin(RenderObject node, RenderObject ancestor) {
    for (RenderObject? o = node; o != null; o = o.parent) {
      if (identical(o, ancestor)) return true;
    }
    return false;
  }
}
