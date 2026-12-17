// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../devtools/semantics_trace.dart';

/// purpose: A visual-only hover/long-press tip for a spot that sits under
///   `ExcludeSemantics` inside a merged semantics node (the message bubble's
///   timestamp). A Material [Tooltip] is an OverlayPortal: its overlay child
///   node is grafted under the Tooltip's own semantics node. Excluded or merged
///   away, that node is not in the tree, so showing the tip sends the overlay
///   node with no parent listing it, an update the desktop accessibility tree
///   rejects (UIA tree collapses on Windows). This tip is an [OverlayEntry]
///   (a plain child of the Overlay, no traversal graft) whose content is under
///   [ExcludeSemantics], so it adds no semantics node at any time. The
///   accessible text is the caller's own label on the enclosing node; this
///   widget carries none.
/// input: message: String — the tip text; child: Widget — the hover target;
///   waitDuration: Duration — mouse dwell before it shows (Tooltip default);
///   longPressDuration: Duration — touch hold before it shows;
///   semanticsTooltip: bool — also give the enclosing node [message] as its
///   semantics tooltip, as a Material Tooltip does, for a spot that is NOT
///   excluded (e.g. inside a MergeSemantics, where the text joins the merged
///   node); a plain Semantics property, no overlay node.
/// output: Widget — [child] with mouse hover and touch long-press tip.
class BCHoverTip extends StatefulWidget {
  const BCHoverTip({
    super.key,
    required this.message,
    required this.child,
    this.waitDuration = const Duration(milliseconds: 500),
    this.longPressDuration = const Duration(milliseconds: 500),
    this.showDuration = const Duration(milliseconds: 1500),
    this.semanticsTooltip = false,
  });

  final String message;
  final Widget child;
  final Duration waitDuration;
  final Duration longPressDuration;
  final Duration showDuration;
  final bool semanticsTooltip;

  @override
  State<BCHoverTip> createState() => _BCHoverTipState();
}

class _BCHoverTipState extends State<BCHoverTip> {
  OverlayEntry? _entry;
  Timer? _showTimer;
  Timer? _hideTimer;
  bool _hovering = false;

  void _scheduleShow(Duration after) {
    _hideTimer?.cancel();
    _showTimer?.cancel();
    if (_entry != null) return;
    _showTimer = Timer(after, _show);
  }

  void _show() {
    _showTimer = null;
    if (!mounted || _entry != null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    final target = box.localToGlobal(box.size.center(Offset.zero));
    final theme = Theme.of(context);
    final tooltipTheme = TooltipTheme.of(context);
    final textStyle =
        tooltipTheme.textStyle ??
        theme.textTheme.bodyMedium!.copyWith(
          color: theme.colorScheme.onInverseSurface,
          fontSize: 12,
        );
    final decoration =
        tooltipTheme.decoration ??
        BoxDecoration(
          color: theme.colorScheme.inverseSurface.withValues(alpha: 0.9),
          borderRadius: const BorderRadius.all(Radius.circular(4)),
        );
    final direction = Directionality.of(context);
    final message = widget.message;
    final entry = OverlayEntry(
      builder: (overlayContext) {
        final Widget content = ExcludeSemantics(
          child: IgnorePointer(
            child: Directionality(
              textDirection: direction,
              child: CustomSingleChildLayout(
                delegate: _BelowOrAbove(
                  target: target,
                  targetHeight: box.size.height,
                ),
                child: DefaultTextStyle(
                  style: textStyle,
                  child: Container(
                    decoration: decoration,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    margin: const EdgeInsets.all(8),
                    child: Text(message, style: textStyle),
                  ),
                ),
              ),
            ),
          ),
        );
        // Diagnostic marker only: with the semantics trace on, the open tip
        // carries an app-defined identifier, so the trace names the overlay
        // node while it exists. Off, the tree is exactly as before (no node).
        return Positioned.fill(
          child: SemanticsTrace.enabled
              ? Semantics(
                  container: true,
                  identifier: 'bchtip.overlay',
                  child: content,
                )
              : content,
        );
      },
    );
    _entry = entry;
    overlay.insert(entry);
    if (kDebugMode) {
      debugPrint('[BCHoverTip] open len=${message.length}');
    }
    _hideTimer?.cancel();
    if (!_hovering) {
      _hideTimer = Timer(widget.showDuration, _hide);
    }
  }

  void _hide() {
    _showTimer?.cancel();
    _showTimer = null;
    _hideTimer?.cancel();
    _hideTimer = null;
    final entry = _entry;
    _entry = null;
    entry?.remove();
    entry?.dispose();
  }

  @override
  void dispose() {
    _hide();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tip = MouseRegion(
      onEnter: (_) {
        _hovering = true;
        _scheduleShow(widget.waitDuration);
      },
      onExit: (_) {
        _hovering = false;
        _hide();
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          if (e.kind == PointerDeviceKind.touch) {
            _scheduleShow(widget.longPressDuration);
          }
        },
        onPointerUp: (e) {
          if (e.kind != PointerDeviceKind.touch) return;
          _showTimer?.cancel();
          _showTimer = null;
          if (_entry != null) {
            _hideTimer?.cancel();
            _hideTimer = Timer(widget.showDuration, _hide);
          }
        },
        onPointerCancel: (e) {
          if (e.kind == PointerDeviceKind.touch) _hide();
        },
        child: widget.child,
      ),
    );
    return widget.semanticsTooltip
        ? Semantics(tooltip: widget.message, child: tip)
        : tip;
  }
}

/// Places the tip below its target, above when it does not fit, clamped to the
/// overlay: the same rule Tooltip uses (positionDependentBox).
class _BelowOrAbove extends SingleChildLayoutDelegate {
  _BelowOrAbove({required this.target, required this.targetHeight});

  final Offset target;
  final double targetHeight;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) => positionDependentBox(
    size: size,
    childSize: childSize,
    target: target,
    verticalOffset: targetHeight / 2 + 8,
    preferBelow: true,
  );

  @override
  bool shouldRelayout(_BelowOrAbove old) =>
      old.target != target || old.targetHeight != targetHeight;
}
