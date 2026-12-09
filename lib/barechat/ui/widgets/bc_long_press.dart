// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BC_LONG_PRESS
/// purpose: Drop-in [GestureDetector] replacement for a message bubble's
/// tap/long-press/double-tap area (REQ-PLAT-020) — the "long-press a
/// message" scenario the requirement's own `verify` text names directly.
/// intent: plain [GestureDetector] hardcodes Flutter's 500ms
/// `kLongPressTimeout` and never vibrates. This wraps the exact same set of
/// recognizers [GestureDetector] would build for these callbacks (a
/// [TapGestureRecognizer], [DoubleTapGestureRecognizer] and
/// [LongPressGestureRecognizer] all competing in the same gesture arena —
/// mirroring GestureDetector's own internal wiring for this combination),
/// except the long-press recognizer's duration comes from
/// [SystemLongPress.duration] (Android's configured accessibility delay)
/// and firing it plays haptic feedback gated by the app's own "Haptic
/// feedback" setting (the iPhone half of this requirement).
/// END_BC_LONG_PRESS
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/features/long_press_timeout.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Vibrates on long-press, gated by the app's own "Haptic feedback" setting
/// (REQ-PLAT-020, the iPhone half: "disable the haptic-feedback setting in
/// app settings; long-press a message — verify no vibration occurs").
/// Shared by [BCLongPress] and any other bespoke long-press site (e.g. the
/// utility copy-to-clipboard long-presses in message_bubble.dart) that
/// can't use [BCLongPress] directly.
void bcHapticFeedback() {
  if (AppState().boolOf(SettingKeys.hapticFeedback)) {
    HapticFeedback.mediumImpact();
  }
}

class BCLongPress extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onDoubleTap;
  final GestureTapDownCallback? onSecondaryTapDown;
  final HitTestBehavior behavior;

  /// REQ-THEME-037: this widget's own `Semantics` wrapper below carries
  /// whatever tap/longPress actions are wired up, but until this was added
  /// it never carried a `label` — so every real caller produced its own,
  /// genuinely separate actionable SemanticsNode (this one, not merged with
  /// [child]'s own already-labeled content) with no name of its own.
  /// Invisible to REQ-THEME-036's original capture because that measurement
  /// never built a single populated message (its test room had no history);
  /// caught here by scrolling a real, populated timeline. Null preserves the
  /// exact prior (unlabeled) behavior for any caller that hasn't been
  /// updated yet.
  final String? semanticLabel;

  /// Names what activating this node does (e.g. "Message options") WITHOUT
  /// being part of its spoken name. A label that merely states the action
  /// is read before the content the node holds; a hint is read after it.
  final String? semanticHint;

  /// Overrides the wait before [onLongPress] fires for this call site.
  /// The default (null) honors the system-configured accessibility delay
  /// (REQ-PLAT-020). The message bubble passes a wait capped just under
  /// Flutter's own kLongPressTimeout: the SelectionArea wrapping the
  /// message body joins the gesture arena deeper (hit testing is
  /// depth-first), so an equal or longer wait there loses the arena to
  /// text selection and the message menu never opens — measured on the
  /// device: with the press on the body text (e.g. keyboard up, right
  /// after composing), the failing runs' menu-time dumps held no menu
  /// nodes at all. The system delay is still honored whenever it is the
  /// shorter one.
  final Duration? longPressDuration;

  const BCLongPress({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onDoubleTap,
    this.onSecondaryTapDown,
    this.behavior = HitTestBehavior.opaque,
    this.semanticLabel,
    this.semanticHint,
    this.longPressDuration,
  });

  @override
  Widget build(BuildContext context) {
    final gestures = <Type, GestureRecognizerFactory>{};

    if (onTap != null || onSecondaryTapDown != null) {
      gestures[TapGestureRecognizer] =
          GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            TapGestureRecognizer.new,
            (instance) {
              instance
                ..onTap = onTap
                ..onSecondaryTapDown = onSecondaryTapDown;
            },
          );
    }

    if (onDoubleTap != null) {
      gestures[DoubleTapGestureRecognizer] =
          GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
            DoubleTapGestureRecognizer.new,
            (instance) => instance.onDoubleTap = onDoubleTap,
          );
    }

    if (onLongPress != null) {
      gestures[LongPressGestureRecognizer] =
          GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
            () => LongPressGestureRecognizer(
              duration: longPressDuration ?? SystemLongPress.duration,
            ),
            (instance) => instance.onLongPress = _onLongPress,
          );
    }

    return Semantics(
      label: semanticLabel,
      hint: semanticHint,
      onLongPress: onLongPress != null ? _onLongPress : null,
      onTap: onTap,
      // REQ-THEME-037: RawGestureDetector, left at its default, ALSO builds
      // its own automatic `_GestureSemantics` node describing the same
      // tap/longPress actions this outer Semantics already declares
      // explicitly — a real, separate, unlabeled SemanticsNode (confirmed
      // via a live semantics-tree dump, not assumed), invisible to
      // REQ-THEME-036's original capture only because that measurement's
      // test room had no messages to build one of. Since every action it
      // would contribute is already declared above, excluding it loses
      // nothing and removes the duplicate unnamed node.
      child: RawGestureDetector(
        behavior: behavior,
        gestures: gestures,
        excludeFromSemantics: true,
        child: child,
      ),
    );
  }

  void _onLongPress() {
    bcHapticFeedback();
    onLongPress!();
  }
}
