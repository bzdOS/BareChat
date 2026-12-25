// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_GESTURES

import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).

/// REQ-CHAT-017: a deliberate left swipe on a message opens the reply
/// composer, with the bubble sliding along and a reply icon growing behind
/// it as visual feedback during the drag — ordinary vertical scrolling and a
/// plain (stationary) long-press never trigger it.
///
/// Built on raw [Listener] pointer events rather than
/// [GestureDetector.onHorizontalDragUpdate]/`End` on purpose: the message
/// body is wrapped in a [SelectionArea] (REQ-CHAT-031, select-and-copy
/// text) for most of its area, and `SelectionArea` owns its own drag
/// recognizer for click/touch-drag text selection — in Flutter's gesture
/// arena, that recognizer (being the more deeply nested competitor for the
/// same pointer) reliably wins over an ancestor `GestureDetector`'s
/// `HorizontalDragGestureRecognizer`, so an arena-based swipe recognizer
/// here would silently never fire over most of the bubble (verified via a
/// standalone repro: an ordinary `GestureDetector(onHorizontalDragUpdate:
/// ...)` wrapping a `SelectionArea` never receives drag callbacks at all).
/// `Listener` sits outside the arena entirely — it always sees every
/// pointer event that hit-tests through it, regardless of which recognizer
/// elsewhere ends up "winning" — so it works over selectable text too.
/// To stay safe against being triggered by an ordinary (or diagonal)
/// vertical scroll, movement is direction-locked by hand: the first
/// [_lockSlop] pixels of net movement decide whether this pointer is being
/// used as a horizontal swipe (only if movement is predominantly
/// horizontal) at all; once locked as "not horizontal", no amount of
/// further sideways wobble during that same scroll can trigger a reply.
class SwipeToReplyGesture extends StatefulWidget {
  final Widget child;
  final VoidCallback? onReply;
  const SwipeToReplyGesture({super.key, required this.child, required this.onReply});

  @override
  State<SwipeToReplyGesture> createState() => _SwipeToReplyGestureState();
}

class _SwipeToReplyGestureState extends State<SwipeToReplyGesture> {
  static const double _triggerThreshold = 56.0;
  static const double _maxDrag = 88.0;
  static const double _lockSlop = 10.0;

  double _dragExtent = 0;
  bool _animateReset = false;
  Offset? _downPosition;
  // null = not yet decided; true = this pointer is a horizontal swipe;
  // false = this pointer turned out to be a vertical/diagonal scroll, so
  // swipe tracking is disabled for the rest of this gesture.
  bool? _isHorizontal;

  void _onPointerDown(PointerDownEvent event) {
    _downPosition = event.position;
    _isHorizontal = null;
  }

  void _onPointerMove(PointerMoveEvent event) {
    final down = _downPosition;
    if (down == null) return;
    final total = event.position - down;
    _isHorizontal ??= total.distance >= _lockSlop
        ? total.dx.abs() > total.dy.abs()
        : null;
    if (_isHorizontal != true) return;
    setState(() {
      _animateReset = false;
      _dragExtent = total.dx.clamp(-_maxDrag, 0.0);
    });
  }

  void _onPointerUp(PointerUpEvent event) => _finish();
  void _onPointerCancel(PointerCancelEvent event) => _finish();

  void _finish() {
    final triggered =
        _isHorizontal == true && -_dragExtent >= _triggerThreshold;
    _downPosition = null;
    _isHorizontal = null;
    if (_dragExtent != 0) {
      setState(() {
        _animateReset = true;
        _dragExtent = 0;
      });
    }
    if (triggered) widget.onReply?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onReply == null) return widget.child;
    final progress = (-_dragExtent / _triggerThreshold).clamp(0.0, 1.0);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.centerRight,
        children: [
          if (_dragExtent < 0)
            Padding(
              // REQ-L10N-002: deliberately left physical — this whole
              // gesture is anchored to a raw negative `dx` (a physical
              // leftward drag, see `_onPointerMove`/`_finish` above) and
              // this Stack's `alignment: Alignment.centerRight` is
              // likewise physical, not Directionality-aware; mirroring
              // just this icon's padding while the gesture and its reveal
              // position stay physical would make the icon land on the
              // wrong side of where the finger actually is under RTL.
              padding: const EdgeInsets.only(right: BCTokens.space12),
              child: Opacity(
                opacity: progress,
                child: BCIcon(
                  BCIcons.reply,
                  size: 16 + 6 * progress,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          AnimatedContainer(
            // REQ-PLAT-038: the 150ms snap-back after a released swipe is
            // purely decorative visual feedback, not load-bearing for the
            // gesture itself — `_finish()` above already resets
            // `_dragExtent`/`_downPosition`/`_isHorizontal` and fires
            // `onReply` synchronously in the same frame, regardless of how
            // long (or whether) this transform animates back to identity
            // afterwards. So an instant snap under reduce-motion is safe:
            // it can't strand the gesture recognizer mid-animation or
            // change when `onReply` fires, only how the bubble looks while
            // returning to rest.
            duration: _animateReset && !reduceMotionOf(context)
                ? const Duration(milliseconds: 150)
                : Duration.zero,
            transform: Matrix4.translationValues(_dragExtent, 0, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

/// REQ-CHAT-033 (desktop/mouse hover-to-select): wraps a message bubble's
/// content so hovering it (real mouse hover — [MouseRegion], not touch)
/// reveals a small unfilled-checkbox affordance; clicking it calls
/// [onHoverSelect] (enters selection mode and selects this message in one
/// action — see [BCMessageBubble.onHoverSelect]'s doc comment) instead of
/// requiring the toolbar's global "Select messages" toggle or its
/// Ctrl+Shift+A shortcut first, previously the only way in. A null
/// [onHoverSelect] (e.g. already in selection mode, or a platform/caller
/// that doesn't wire one) renders [child] completely unchanged — no
/// MouseRegion, no extra Stack — so this never affects hit-testing/layout
/// when unused, and costs touch-only platforms nothing.
class HoverSelectRegion extends StatefulWidget {
  final Widget child;
  final VoidCallback? onHoverSelect;
  const HoverSelectRegion({super.key, required this.child, required this.onHoverSelect});

  @override
  State<HoverSelectRegion> createState() => _HoverSelectRegionState();
}

class _HoverSelectRegionState extends State<HoverSelectRegion> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final onHoverSelect = widget.onHoverSelect;
    if (onHoverSelect == null) return widget.child;
    final l10n = Localizations.of<L10n>(context, L10n);
    final theme = Theme.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          widget.child,
          if (_hovering)
            Positioned(
              top: -5,
              left: -5,
              // REQ-THEME-019: was a bare GestureDetector — reachable by
              // mouse/touch only, invisible to keyboard focus traversal.
              // Material + InkWell is focusable and Enter/Space-activatable
              // by default, same fix as elsewhere in this file. Note this
              // only closes part of the gap: this whole affordance is still
              // gated behind `_hovering` (real mouse hover only, see the
              // class doc comment above), so a keyboard-only user still has
              // no way to make it appear in the first place — fixing that
              // would mean redesigning when this checkbox renders at all,
              // out of scope for this pass's narrow GestureDetector fix.
              child: Semantics(
                button: true,
                label:
                    l10n?.chatViewSelectMessageTooltip ?? 'Select this message',
                child: Material(
                  type: MaterialType.circle,
                  color: BCTokens.light.transparent,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onHoverSelect,
                    child: Tooltip(
                      message:
                          l10n?.chatViewSelectMessageTooltip ??
                          'Select this message',
                      child: ExcludeSemantics(
                        child: Container(
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surface,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: theme.colorScheme.outline,
                              width: 1.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                // Fixed on purpose: a neutral black drop shadow.
                                color: BCTokens.dark.scrim.withValues(
                                  alpha: 38 / 255,
                                ),
                                blurRadius: 3,
                              ),
                            ],
                          ),
                          padding: const EdgeInsets.all(BCTokens.space2),
                          child: BCIcon(
                            BCIcons.circle,
                            size: 14,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
