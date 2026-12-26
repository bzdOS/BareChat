// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: bc_hover_float
// PURPOSE: what appears by a message under the mouse pointer floats in the
//   overlay beside its bubble: the message keeps its place, neither it nor its
//   neighbours are covered, and what floats can be pointed at and pressed.
// PUBLIC_API: BCHoverFloat; BCHoverAnchor (marks the bubble inside a child)
// END_AI_HEADER

import 'package:flutter/material.dart';

/// Where [BCHoverFloat] puts what it shows.
enum BCHoverPlace {
  /// Beside the bubble, on the side the list leaves free: after another's
  /// message, before one's own, level with its top. Where the width does not
  /// allow it, above the child, else below it, else over the edge of the list
  /// farthest from the pointer.
  asideStart,
  asideEnd,

  /// Beside the child, on the side the text starts on.
  beside,
}

/// Marks the bubble within the child of an enclosing [BCHoverFloat], which
/// then stands by the bubble and not by the whole row.
class BCHoverAnchor extends StatelessWidget {
  const BCHoverAnchor({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final host = context
        .dependOnInheritedWidgetOfExactType<_HoverScope>()
        ?.host;
    return host == null ? child : KeyedSubtree(key: host._anchor, child: child);
  }
}

class _HoverScope extends InheritedWidget {
  const _HoverScope({required this.host, required super.child});

  final _BCHoverFloatState host;

  @override
  bool updateShouldNotify(_HoverScope old) => old.host != host;
}

/// Shows [float] by [child] while the mouse is over the child or over [float].
///
/// The float is placed during the overlay's layout, not by a follower layer: a
/// tooltip inside a follower cannot find where it is and throws.
class BCHoverFloat extends StatefulWidget {
  const BCHoverFloat({
    super.key,
    required this.child,
    required this.float,
    required this.place,
  });

  /// The room a [BCHoverPlace.beside] float takes by its child.
  static const double besideWidth = 24;
  static const double besideHeight = 32;

  final Widget child;

  /// Built while shown; [hide] takes it away, as after a press on it.
  final Widget Function(BuildContext context, VoidCallback hide) float;
  final BCHoverPlace place;

  @override
  State<BCHoverFloat> createState() => _BCHoverFloatState();
}

/// A float inside the child of another one belongs to it: the outer one keeps
/// showing while the pointer is on the inner one, shows it along with itself
/// and leaves it its room.
class _BCHoverFloatState extends State<BCHoverFloat> {
  final _portal = OverlayPortalController();
  final _anchor = GlobalKey();
  final _inner = <_BCHoverFloatState>{};
  _BCHoverFloatState? _outer;
  bool _onChild = false;
  bool _onFloat = false;
  bool _onInner = false;
  bool _outerShown = false;

  /// The list the child scrolls in, in the overlay's coordinates, where the
  /// pointer came into the child, and the bubble within the child.
  Rect _list = Rect.zero;
  double _pointer = 0;
  Rect? _bubble;

  bool get _hovered => _onChild || _onFloat || _onInner;
  bool get _shown => _hovered || _outerShown;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final outer = context
        .dependOnInheritedWidgetOfExactType<_HoverScope>()
        ?.host;
    if (outer == _outer) return;
    _outer?._inner.remove(this);
    _outer = outer?.._inner.add(this);
  }

  @override
  void didUpdateWidget(BCHoverFloat oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_shown) return;
    // the message may have changed its size under the pointer
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_shown) return;
      final bubble = _measureBubble();
      if (bubble != _bubble) setState(() => _bubble = bubble);
    });
  }

  @override
  void dispose() {
    _outer?._inner.remove(this);
    super.dispose();
  }

  Rect? _measureBubble() {
    final row = context.findRenderObject();
    final bubble = _anchor.currentContext?.findRenderObject();
    if (row is! RenderBox || bubble is! RenderBox || !bubble.hasSize) {
      return null;
    }
    return bubble.localToGlobal(Offset.zero, ancestor: row) & bubble.size;
  }

  void _change(VoidCallback change) {
    if (!mounted) return;
    final hovered = _hovered;
    setState(change);
    if (hovered == _hovered) return;
    for (final inner in _inner.toList()) {
      inner._follow(_hovered);
    }
  }

  void _follow(bool shown) {
    if (!mounted) return;
    setState(() => _outerShown = shown);
    if (shown) _portal.show();
  }

  void _enter(Offset pointer) {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final list = Scrollable.maybeOf(context)?.context.findRenderObject();
    _change(() {
      if (!_hovered) {
        _list = list is RenderBox
            ? list.localToGlobal(Offset.zero, ancestor: overlay) & list.size
            // no list: the screen under the app bar
            : Rect.fromLTRB(
                0,
                Scaffold.maybeOf(context)?.appBarMaxHeight ?? 0,
                overlay.size.width,
                overlay.size.height,
              );
        _pointer = overlay.globalToLocal(pointer).dy;
        _bubble = _measureBubble();
      }
      _onChild = true;
    });
    _portal.show();
  }

  void _overFloat(bool over) {
    _change(() => _onFloat = over);
    _outer?._change(() => _outer!._onInner = over);
  }

  void _hide() {
    _change(() => _onChild = _onFloat = _onInner = false);
    _follow(false);
    _outer?._change(() => _outer!._onInner = false);
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return MouseRegion(
      onEnter: (e) => _enter(e.position),
      onExit: (_) => _change(() => _onChild = false),
      child: OverlayPortal.overlayChildLayoutBuilder(
        controller: _portal,
        overlayChildBuilder: (context, info) {
          if (!_shown) return const SizedBox.shrink();
          final child = MatrixUtils.transformRect(
            info.childPaintTransform,
            Offset.zero & info.childSize,
          );
          return CustomSingleChildLayout(
            delegate: _Placed(
              child: child,
              bubble: _bubble?.shift(child.topLeft) ?? child,
              list: _list,
              pointer: _pointer,
              place: widget.place,
              rtl: rtl,
              // a float of the bubble's own stands before it already
              taken:
                  widget.place == BCHoverPlace.asideStart && _inner.isNotEmpty
                  ? BCHoverFloat.besideWidth
                  : 0,
            ),
            child: MouseRegion(
              onEnter: (_) => _overFloat(true),
              onExit: (_) => _overFloat(false),
              // its own Material: the ink of its buttons is painted here,
              // not on the list underneath
              child: Material(
                type: MaterialType.transparency,
                child: widget.float(context, _hide),
              ),
            ),
          );
        },
        child: _HoverScope(host: this, child: widget.child),
      ),
    );
  }
}

class _Placed extends SingleChildLayoutDelegate {
  _Placed({
    required this.child,
    required this.bubble,
    required this.list,
    required this.pointer,
    required this.place,
    required this.rtl,
    required this.taken,
  });

  final Rect child;
  final Rect bubble;
  final Rect list;
  final double pointer;
  final BCHoverPlace place;
  final bool rtl;
  final double taken;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final width = childSize.width;
    final height = childSize.height;
    if (place == BCHoverPlace.beside) {
      return Offset(rtl ? child.right : child.left - width, child.top);
    }
    final right = (place == BCHoverPlace.asideEnd) != rtl;
    final aside = right ? bubble.right + taken : bubble.left - taken - width;
    if (aside >= list.left && aside + width <= list.right) {
      final lowest = list.bottom - height;
      final y = bubble.top < list.top
          ? list.top
          : bubble.top > lowest
          ? lowest
          : bubble.top;
      return Offset(aside, y);
    }
    final x = right ? child.right - width : child.left;
    final double y;
    if (child.top - height >= list.top) {
      y = child.top - height;
    } else if (child.bottom + height <= list.bottom) {
      y = child.bottom;
    } else {
      y = pointer > list.center.dy ? list.top : list.bottom - height;
    }
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_Placed old) =>
      old.child != child ||
      old.bubble != bubble ||
      old.list != list ||
      old.pointer != pointer ||
      old.place != place ||
      old.rtl != rtl ||
      old.taken != taken;
}
