// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: bc_hover_float
// PURPOSE: what appears by a message under the mouse pointer floats in the
//   overlay beside its bubble: the message keeps its place, neither it nor its
//   neighbours are covered, and what floats can be pointed at and pressed.
//   It is an OverlayEntry and not an OverlayPortal: the portal's nodes reach
//   the engine without a parent, and the desktop accessibility tree rejects
//   such an update (UIA collapses on Windows).
// PUBLIC_API: BCHoverFloat; BCHoverAnchor (marks the bubble inside a child)
// END_AI_HEADER

import 'dart:async';

import 'package:flutter/gestures.dart';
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
/// The float is placed by the child's place at the time it appears: scrolling
/// takes it away, and the next move of the mouse brings it back. Dismissed
/// after a choice is made, it stays away until the mouse leaves the child.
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

  /// Built while shown; [hide] dismisses it, as after a press on it.
  final Widget Function(BuildContext context, VoidCallback hide) float;
  final BCHoverPlace place;

  /// Dismisses what floats by the outermost [BCHoverFloat] around [context]:
  /// the choice it offers has been made by other means.
  static void dismiss(BuildContext context) {
    var host = context.getInheritedWidgetOfExactType<_HoverScope>()?.host;
    while (host?._outer != null) {
      host = host!._outer;
    }
    host?._dismiss();
  }

  @override
  State<BCHoverFloat> createState() => _BCHoverFloatState();
}

/// A float inside the child of another one belongs to it: the outer one keeps
/// showing while the pointer is on the inner one, shows it along with itself
/// and leaves it its room.
class _BCHoverFloatState extends State<BCHoverFloat> {
  final _anchor = GlobalKey();
  final _inner = <_BCHoverFloatState>{};
  _BCHoverFloatState? _outer;
  OverlayEntry? _entry;
  ScrollPosition? _position;
  bool _onChild = false;
  bool _onFloat = false;
  bool _onInner = false;
  bool _outerShown = false;
  bool _scrolledAway = false;
  bool _dismissed = false;

  /// Where on the screen the mouse was last seen on the child or the float.
  Offset? _at;

  /// In the overlay's coordinates: the child, the list it scrolls in and where
  /// the pointer came in; and the bubble within the child.
  Rect _child = Rect.zero;
  Rect _list = Rect.zero;
  double _pointer = 0;
  Rect? _bubble;

  bool get _hovered => _onChild || _onFloat || _onInner;
  bool get _open => !_dismissed && _hovered;
  bool get _shown => !_dismissed && (_hovered || _outerShown);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final outer = context
        .dependOnInheritedWidgetOfExactType<_HoverScope>()
        ?.host;
    if (outer != _outer) {
      _outer?._inner.remove(this);
      _outer = outer?.._inner.add(this);
    }
    final position = Scrollable.maybeOf(context)?.position;
    if (position != _position) {
      _position?.removeListener(_scrolled);
      _position = position?..addListener(_scrolled);
    }
    // another page or a dialog over this one: the entry would stay above it
    if (ModalRoute.of(context)?.isCurrent == false) {
      _onChild = _onFloat = _onInner = _outerShown = false;
      _remove();
    }
    _refresh();
  }

  @override
  void didUpdateWidget(BCHoverFloat oldWidget) {
    super.didUpdateWidget(oldWidget);
    _refresh();
  }

  @override
  void dispose() {
    _outer?._inner.remove(this);
    _position?.removeListener(_scrolled);
    _remove();
    super.dispose();
  }

  /// The message, its theme or its language may have changed under the float.
  void _refresh() {
    if (_entry == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _entry == null) return;
      _measure();
      _entry!.markNeedsBuild();
    });
  }

  void _measure() {
    final overlay = Overlay.of(context).context.findRenderObject();
    final row = context.findRenderObject();
    if (overlay is! RenderBox || row is! RenderBox || !row.hasSize) return;
    _child = row.localToGlobal(Offset.zero, ancestor: overlay) & row.size;
    final list = Scrollable.maybeOf(context)?.context.findRenderObject();
    _list = list is RenderBox
        ? list.localToGlobal(Offset.zero, ancestor: overlay) & list.size
        // no list: the screen under the app bar
        : Rect.fromLTRB(
            0,
            Scaffold.maybeOf(context)?.appBarMaxHeight ?? 0,
            overlay.size.width,
            overlay.size.height,
          );
    final bubble = _anchor.currentContext?.findRenderObject();
    _bubble = bubble is RenderBox && bubble.hasSize
        ? bubble.localToGlobal(Offset.zero, ancestor: overlay) & bubble.size
        : null;
  }

  void _remove() {
    final entry = _entry;
    _entry = null;
    entry?.remove();
    entry?.dispose();
  }

  /// Puts the entry up or takes it down, as [_shown] says.
  void _sync() {
    if (!_shown) {
      // not at once: the mouse leaves one region before it enters the next,
      // and an entry taken down in between would come back as a new one
      scheduleMicrotask(() {
        if (!_shown) _remove();
      });
    } else if (_entry == null) {
      _measure();
      final overlay = Overlay.of(context);
      final entry = _entry = OverlayEntry(builder: _floating);
      overlay.insert(entry);
    } else {
      _entry!.markNeedsBuild();
    }
  }

  void _change(VoidCallback change) {
    if (!mounted) return;
    final open = _open;
    change();
    _sync();
    if (open == _open) return;
    for (final inner in _inner.toList()) {
      inner._follow(_open);
    }
  }

  void _follow(bool shown) {
    if (!mounted) return;
    _outerShown = shown;
    if (!shown) _onFloat = false;
    _sync();
  }

  void _enter(Offset pointer) {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    _scrolledAway = false;
    _change(() {
      if (!_hovered) _pointer = overlay.globalToLocal(pointer).dy;
      _onChild = true;
    });
  }

  void _overFloat(bool over) {
    _change(() => _onFloat = over);
    _outer?._change(() => _outer!._onInner = over);
    if (!over) {
      _left();
      _outer?._left();
    }
  }

  /// The mouse has left a region: once it is in none of them, what was
  /// dismissed may show again. Not at once: it leaves one before it enters
  /// the next.
  void _left() {
    scheduleMicrotask(() {
      if (mounted && _dismissed && !_hovered) {
        _change(() => _dismissed = false);
      }
    });
  }

  /// Takes the float away until the mouse has left. With the mouse elsewhere
  /// than on the child there is nothing to wait for.
  void _dismiss() {
    final at = _at;
    var onChild = false;
    if (mounted && at != null) {
      _measure();
      final overlay =
          Overlay.of(context).context.findRenderObject()! as RenderBox;
      onChild = _child.contains(overlay.globalToLocal(at));
    }
    _change(() {
      // the float goes from under the mouse without an exit event
      _onFloat = _onInner = _outerShown = false;
      if (!onChild) _onChild = false;
      _dismissed = onChild;
    });
    _outer?._change(() => _outer!._onInner = false);
  }

  void _hide() {
    _change(() => _onChild = _onFloat = _onInner = false);
    _follow(false);
    _outer?._change(() => _outer!._onInner = false);
  }

  void _scrolled() {
    if (_entry == null) return;
    _scrolledAway = true;
    _hide();
  }

  Widget _floating(BuildContext _) {
    if (!mounted) return const SizedBox.shrink();
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final overlay = Overlay.of(context).context;
    final float = Directionality(
      textDirection: Directionality.of(context),
      child: MouseRegion(
        onEnter: (_) => _overFloat(true),
        onExit: (_) => _overFloat(false),
        child: Listener(
          onPointerDown: (e) => _at = e.position,
          // the wheel over the float still moves the list under it
          onPointerSignal: (e) {
            final position = _position;
            if (e is! PointerScrollEvent || position == null) return;
            GestureBinding.instance.pointerSignalResolver.register(
              e,
              (_) => position.pointerScroll(e.scrollDelta.dy),
            );
          },
          // its own Material: the ink of its buttons is painted here
          child: Material(
            type: MaterialType.transparency,
            child: Builder(builder: (inner) => widget.float(inner, _dismiss)),
          ),
        ),
      ),
    );
    return Positioned.fill(
      child: CustomSingleChildLayout(
        delegate: _Placed(
          child: _child,
          bubble: _bubble ?? _child,
          list: _list,
          pointer: _pointer,
          place: widget.place,
          rtl: rtl,
          // a float of the bubble's own stands before it already
          taken: widget.place == BCHoverPlace.asideStart && _inner.isNotEmpty
              ? BCHoverFloat.besideWidth
              : 0,
        ),
        // the theme of the message, not of the overlay
        child: InheritedTheme.capture(from: context, to: overlay).wrap(float),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (e) {
      _at = e.position;
      _enter(e.position);
    },
    onHover: (e) {
      _at = e.position;
      if (_scrolledAway) _enter(e.position);
    },
    onExit: (_) {
      _at = null;
      _change(() => _onChild = false);
      _left();
    },
    child: _HoverScope(host: this, child: widget.child),
  );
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
