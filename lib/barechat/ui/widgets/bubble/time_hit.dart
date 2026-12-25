// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_TIME_HIT

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).

/// Marks the footer time's tap box so [TimeHitSurface] can find it.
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
  _RenderTimeAnchor? _findAnchor(RenderObject node) {
    _RenderTimeAnchor? found;
    void visit(RenderObject o) {
      if (found != null) return;
      if (o is _RenderTimeAnchor) {
        found = o;
        return;
      }
      o.visitChildren(visit);
    }

    node.visitChildren(visit);
    return found;
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final anchor = _findAnchor(this);
    if (anchor == null || !anchor.hasSize || !anchor.attached) {
      return super.hitTest(result, position: position);
    }
    final toThis = anchor.getTransformTo(this);
    final box = MatrixUtils.transformRect(toThis, Offset.zero & anchor.size);
    final area = Rect.fromCenter(
      center: box.center,
      width: box.width < 48 ? 48 : box.width,
      height: box.height < 48 ? 48 : box.height,
    );
    if (!area.contains(position)) {
      return super.hitTest(result, position: position);
    }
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
